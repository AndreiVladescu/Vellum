# Vellum — Design Document

Vellum is a personal library manager for both digital books (PDF, EPUB, …) and
physical books (shelf location, loan tracking), presented as a visual bookshelf
where you browse **spines**, not cover grids.

> Near-term to-do and known issues live in [`docs/BACKLOG.md`](docs/BACKLOG.md);
> the architecture + feature roadmap is
> [`docs/IMPROVEMENT_PLAN_5.md`](docs/IMPROVEMENT_PLAN_5.md).

## Goals

- One app codebase for desktop (Linux/Windows/macOS) and Android.
- Works fully offline as a standalone app with a local database.
- Optionally connects to a self-hosted server that holds the shared library.
- Visual-first UI: swipeable shelves, books shown spine-out, organized into
  panes/collections/genres.
- Automatic metadata fetch (title, authors, genre, description, cover) after
  adding a book.
- Integrated reader for PDF and EPUB.
- Physical book tracking: where a book lives, who borrowed it and when.

## Stack

| Piece | Choice | Notes |
|---|---|---|
| App (desktop + Android) | Flutter / Dart | Single codebase, custom-drawn shelf UI |
| App database | SQLite via `drift` | Typed queries, migrations, reactive streams |
| PDF rendering | `pdfrx` | |
| EPUB rendering | in-house parser + `flutter_widget_from_html_core` | an EPUB is a zip; `archive` + `xml` parse the OPF spine |
| Server | Rust — `axum` + `sqlx` | Single static binary, easy self-hosting |
| Server database | SQLite | One binary + one `.db` file; trivial backup |
| Book files & images | Filesystem | DB stores paths + hashes, not blobs |
| Metadata sources | Open Library, Google Books, national libraries | Lookup by ISBN or title/author |

## Architecture: local-first

The app **always** operates against its local SQLite database and local file
store. Standalone mode is exactly that and nothing more.

A repository layer inside the app abstracts where data comes from:

- **Standalone mode** — repository reads/writes local storage only.
- **Connected mode** — same local storage, plus a sync engine that pulls
  metadata, covers, and book files from the server and pushes local books
  (with their covers and files) back.

The server is deliberately boring: a REST API over (nearly) the same schema,
plus blob storage for book files and images. Later: an OPDS feed so existing
e-reader apps can browse the server too.

```
┌────────────────────────┐        ┌─────────────────────────┐
│ Flutter app            │        │ Rust server (optional)  │
│                        │  REST  │                         │
│  UI ── repository ─────┼────────┼── axum API              │
│         │              │  sync  │      │                  │
│  SQLite (drift)        │        │  SQLite (sqlx)          │
│  files/ covers/        │        │  files/ covers/         │
└────────────────────────┘        └─────────────────────────┘
```

## Server: accounts, RBAC & sharing

The server turns one library into a shared one. It is multi-user; the app stays
single-user and offline. These tables are **server-only** (migration
`0003_users_and_sharing.sql`) and are not mirrored in the app's drift schema.

- **app_user** — email, display name, Argon2 password hash, `is_master` flag.
  The **first** account created becomes the master (library owner/admin);
  afterwards registration is closed and the master provisions member accounts.
  `GET /api/auth/registration` reports whether that window is still open (and
  whether `VELLUM_BOOTSTRAP_TOKEN` guards it), so a client with no account can
  offer the right form instead of guessing — the console showed a login box on a
  server with nobody to log in as. It discloses nothing that POSTing to
  `/auth/register` wouldn't, and answers a permanent "closed" once a master
  exists.
- **session** — opaque bearer tokens (only their SHA-256 is stored), 30-day
  expiry. Sent as `Authorization: Bearer <token>`.
- **book.owner_id** — every book belongs to the account that added it.
- **book_group** / **book_group_item** — shareable collections, distinct from
  the (also synced, but unrelated) `shelf` panes.
- **share** — a grant from an owner to another account. `scope` is `all`
  (the owner's whole library), `group`, or `book`; `permission` is `viewer`
  (read) or `editor` (read + modify).
- **share_link** — a public link (SHA-256 stored) giving anonymous **read**
  access to a **single** book, for people without an account. Optional expiry
  (a date or `+N days`) and an optional use cap (`max_uses = 1` → a one-time
  download); revocable. `/p/{token}` is a friendly landing page and
  `/api/public/{token}/file` is the (use-consuming) download.

Access is resolved per request: a caller may see a book if they are the master,
own it, or reach it through any share (all / group / book). A shared tag passes
on only the books its owner owns, unless that owner is a master: anyone may tag
a book they can see, and sharing the tag must not hand on somebody else's
(`books::tag_passes_on_book`, checked where a share is read). Editing needs
`editor`; deleting needs ownership. Endpoints: `/api/auth/*`, `/api/users`,
`/api/books`, `/api/deletions` (delete tombstones for sync), `/api/groups`,
`/api/shares`, `/api/share-links`, and the unauthenticated `/api/public/{token}`. Cover images and book files are stored
as filesystem blobs under `VELLUM_DATA_DIR` and served, access-checked, from
`/api/books/{id}/cover` and `/api/files/{id}`. Auth is a bearer token or HTTP
Basic (email:password), the latter so e-readers can use the OPDS catalog at
`/opds`. Port is `VELLUM_PORT` (default 3000), public link base is
`VELLUM_PUBLIC_URL`, and the max upload size is `VELLUM_MAX_UPLOAD_MB` (default
2048). The cover and file endpoints also accept the token as a `?token=` query
param, so a browser `<img>` (cover) or `<a download>` (file) works without an
Authorization header. A `?token=` is honored **only** on `GET`s to a book cover
(`/api/books/{id}/cover`) or a file download (`/api/files/...`); every other
endpoint requires the header, so a token leaked into a log or history can't be
replayed against a mutating call. (Caveat: query-string tokens can still leak
into proxy/access logs and browser history; a future refinement is short-lived
per-resource tokens. The server speaks plain HTTP and should sit behind a TLS reverse proxy —
see **Deployment**.) The app keeps its own session token in the platform secure
store (Keychain / libsecret / Keystore), not plaintext prefs, and defaults new
server URLs to `https://`.

For book discovery the server runs the **same metadata search** as the app
(`GET /api/metadata/search`); `POST /api/books/from-search` adds a chosen
result, fetching its description and cover. See **Metadata fetching** below.

The server also hosts its own **web admin console** at `/` (embedded HTML/JS,
no external assets): a spreadsheet-like table of books where you select rows,
add/remove tags (groups) in bulk or per book, delete several at once, add books
(search online or create custom, optionally attaching a file), drag-and-drop
(or click to upload) a PDF/EPUB or cover image onto a row — validated by magic
bytes — and mint public links with an expiry date and one-time-download option.
The table is built for **managing at scale**: live search, click-to-sort
columns, filters by tag / untagged / missing metadata (no file, cover, year, or
author), show/hide columns and a density toggle (both remembered), a cover
thumbnail and file/cover status dots, **inline** title/year editing
(double-click), **bulk** publisher/year edits and a shared file/cover applied to
the selection, **CSV/JSON export** of the filtered rows, **CSV import** (title
required; deduped by title), and keyboard nav (`/` search, arrows, space to
select, enter to open). To render the Author and file columns without a per-row
round-trip, `GET /api/books` is enriched with `authors[]` and `file_count`
(response-only; the app's pull ignores the extra fields).
Clicking a book opens a **detail view** — cover, metadata, tags, and files —
where you edit fields in place, **download the book file** directly, **change
the cover** (the cover shows and reveals a *Change cover* affordance on hover),
and **upload** a file (with a live upload-progress bar, since big books take a
while). It is the primary way to manage the library; the app's Sharing screen
covers the same
endpoints for on-device use.

**Themes.** The app and the console share three designed themes, Vellum, Dusk
and Spore, each in light and dark, plus three title typefaces. The palettes are
written twice and kept in step by hand: `app/lib/settings/app_look.dart` and
`server/web/theme.css`. In the app a scheme made from one accent colour is the
alternative to a theme; the console has only the themes. The console's choice
is per browser (`localStorage`), put on `<html>` by `web/theme.js` before the
first paint, and the standalone pages (shared book, invitation, reading room)
follow it. Fonts are bundled in both, never fetched.

**The console is a folder of ES modules** (`server/web/console/`), one per page
or concern — the API client, state, dialogs, the books table, import, detail,
loans, shares, people, mail and so on — with `main.js` as the entry point. It
was one 3,000-line script, which is how a stored-XSS fix had to touch thirty
call sites and why finding anything meant searching. Plain modules rather than a
bundler: the browser already resolves `import`, the CSP's `script-src 'self'`
already allows same-origin module scripts, and a build step is a toolchain the
server's single-binary story would then depend on. Each file is listed by name
in `web.rs` and embedded with `include_str!`; the route serves only names in
that list (so there is no path to traverse, and `package.json`, there only so
Node reads the files as modules, is never served), and `tests/console_assets.rs`
fails if a file in the folder is missing from it. Two seams keep the old shape
working: `main.js` puts every exported function on `window`, because inline
`onclick="…"` handlers look names up there; and the Node tests load the same
files joined into one strict classic script (`web/tests/console_source.js`), so
they still call the console's functions as globals.

**Navigation is four groups, and every page has an address** (`router.js`):
*Library* (books; import and new tag as dialogs), *Lending* (loans, borrow
requests, reminders), *People and sharing* (people and invitations, shares and
links, rooms), *Server* (statistics, activity log; certificate and email setup
as dialogs). It replaced a Manage menu that held ten unrelated things in the
order they were built. Addresses are hash routes — `#/lending/loans` — because
the server serves the console at `/` only, and a hash never reaches it: reload,
back/forward and bookmarks work with no catch-all route on the server, and a
bookmark survives having to sign in first. The hash is the source of truth: a
nav item is a plain link, leaving a page (its back link, Escape) changes the
address, and the page is drawn from the address, so the two cannot disagree.
Pages get addresses and dialogs do not; a dialog is a question asked on top of a
page, and reloading into a half-filled import is not something to bookmark. That
is also why statistics, activity and rooms, which were dialogs, became pages:
they are lists you read. An unknown address, or one this account may not open,
is *replaced* (not pushed, so Back does not bounce) with the books.

The nav hides the four master-only pages (and email setup) from a member, using
the `is_master` the sign-in already returned, kept in `sessionStorage` beside the
token. That is a courtesy, not a gate — the endpoints answer 403 regardless —
and it only ever removes: a tab whose role is unknown is offered everything, as
before, and a page whose loader is refused falls back to the books.

**The frame is the app's: content first, one bar at the top.** The four
groups are menus in the header (`menus.js`: arrow keys, Escape closes and returns
focus), so the book table has the full width. The bar under it holds the current
page's tools: search, filters, saved views and *Add book* on the books, the way
back and that page's actions elsewhere. A selection brings its own bar along the bottom,
so ticking a row never moves the rows.
At 800px and below the groups fold behind one Menu button, the filters behind
another, and each book becomes a short block instead of a row. The page itself
never scrolls sideways; a table with too many columns does, in its own box. On a
route change focus moves to the page's heading, so a screen reader says where
you landed.

## Email (optional)

Off unless `VELLUM_SMTP_HOST` and `VELLUM_MAIL_FROM` are set (plan 5 #31), because
a LAN-only server should need no outbound SMTP, no credential, and no egress. When
it *is* configured, `mail` appears in `GET /api/capabilities` — a conditional
capability, unlike the rest — so the app can hide "Forgot password?" rather than
offer a button that can only fail. A misconfiguration stops the server at boot
instead of surfacing weeks later as a reset that silently doesn't arrive.

**Password reset** is `POST /api/auth/forgot` → emailed
`${PUBLIC_URL}/reset/<token>` → `POST /api/auth/reset`. Three properties carry
the security of it:

- `forgot` **always answers the same thing** — "if that email exists, a link was
  sent" — whether or not the address is real, whether or not the mail send
  succeeded, and whether or not mail is even configured. Anything else makes it an
  account-existence oracle. It is throttled per email *and* per IP, checked before
  the lookup so a rate limit is indistinguishable from a missing account too.
- Only the token's **SHA-256** is stored (as with sessions), so a backup or a
  snapshot contains nothing replayable. Tokens last an hour, work once, and a new
  request invalidates the previous link.
- Redeeming one **drops every existing session** for that account: resetting is
  what someone does when they fear they are compromised.

**Invites** close the loop: registration shuts after the first account, so
`POST /api/invites` (master-only) mints a 14-day single-use token and emails a
join link, optionally carrying a share to apply on redemption. Two choices worth
noting — the account is created under the **invited address**, never one the
redeemer supplies, so a forwarded link can't become an open registration
endpoint; and when mail is off the link is **returned to the master** instead of
the invite being refused, because a LAN server without SMTP still needs to add
people. Re-inviting an address supersedes the previous link.

Both token-bearing paths (`/reset/<token>`, `/join/<token>`) are **redacted** by
the request logger — see L8 in `docs/SECURITY_AUDIT.md`.

The **app** shows "Forgot your password?" only when the server it is pointed at
advertises `mail` — probed from the unauthenticated capability endpoint as the
address is typed, since a reset by definition has no session. Its confirmation is
deliberately non-committal ("if that address has an account…") and is shown even
when the request fails: echoing success would turn the sign-in screen into the
account-existence oracle the server took care not to be.

## Observability

Every response carries an **`X-Request-Id`** (plan 5 #37) — echoed when the caller
supplies one, generated otherwise — which appears in the server's log line for that
request *and* in the body of an error response. That last part is the point: a user
can paste one string from an app error into an issue, and the operator can find the
request. An inbound id is sanitised (printable ASCII, 64 chars) before it reaches a
log line, so a caller can't forge log entries with it.

The middleware is a plain `axum::middleware::from_fn` rather than
`tower-http`'s `TraceLayer`: it is one header, one span and one log line, and the
server keeps its dependency surface deliberately small. One subtlety worth knowing
if you touch it — the span must be attached with `.instrument()`, not
`span.enter()`, because a guard is dropped at the first `.await` and the id would
then be missing from exactly the slow requests worth diagnosing.

**Copy diagnostics** (app) is Preferences → *Library health* → *Copy diagnostics*: a short
plain-text report for a bug report — app version and flavour, platform, schema version,
*counts* of books, files, shelves, copies, annotations and sessions, whether a server is
configured (and its advertised version and features, if the app already asked), and the
last ~30 errors. Those come from an in-memory ring buffer (`diagnostics/error_log.dart`)
chained onto `FlutterError.onError` and `PlatformDispatcher.onError`, with the previous
handlers still called; nothing is written to disk or sent. The report is built by a pure
function, never carries a title, author, file name, server address or account, and has the
home and data directories scrubbed out of error text — which is free text, so it opens with
a request to read it before posting.

`GET /api/admin/stats` (master-only) backs the console's **Server** dialog: library
counts, blob bytes on disk, and database size *including its WAL sidecars* — in WAL
mode the `-wal` file is part of the database, and reporting only the `.db`
understates it badly right after a large import. No Prometheus, no OpenTelemetry:
for a personal server, logs plus one stats endpoint are the right size.

## Deployment

> The operator-facing guide — Docker, compose with automatic TLS, systemd, the
> full environment-variable table, backups and upgrades — is
> [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) (plan 5 #36). This section is the
> design rationale behind it.

**Two TLS stories, and you pick one.** Behind a reverse proxy (Caddy, nginx,
Traefik) the server speaks plain HTTP and the proxy terminates TLS — the right
answer when you have a domain, and what `docker-compose.yml` sets up. On a LAN
with no domain, `VELLUM_TLS=1` makes the server generate and *reuse* a
self-signed certificate (stable across restarts, so the fingerprint the app
pinned stays valid) which the app imports. Running both at once means debugging
both. Either way, set **`VELLUM_PUBLIC_URL`** to the address users actually
reach, because minted share links embed it.

**Shipping.** A multi-stage `Dockerfile` builds the binary and ships it on
`debian-slim` — deliberately not `scratch`, since the PDF cover/text fallback
shells out to `pdftoppm`/`pdftotext` and an empty userland would silently lose
it. The image runs as an unprivileged user, keeps database and blobs in one
volume, and health-checks `/health` with a real request. A `v*` tag builds
musl-static Linux binaries plus Windows, macOS and the Android artefacts.

**One-command backup.** `GET /api/admin/snapshot` (master-only) streams a tar of
a `VACUUM INTO` copy of the database plus the blobs (covers, book files, photos
of copies, avatars: `admin::BLOB_DIRS`) — consistent without
touching the live WAL, which is the trap in doing it by hand.
`POST /api/admin/sweep` reports rows whose blobs are missing and blobs no row
references, deleting nothing unless asked (plan 5 #12) — the server-side
counterpart of the app's library health check.

**Back up the `.db` file and the data dir together** — the database stores blob
*paths*, so the two are only meaningful as a pair. The database runs in **WAL
mode**, so its `-wal`/`-shm` sidecar files are part of the state: back them up
alongside the `.db`, or run `PRAGMA wal_checkpoint(TRUNCATE)` before copying the
`.db` on its own. The app defaults new server URLs to `https://` and warns when
a URL is unencrypted.

## Writing to the server's database

**Every transaction that writes uses `write_tx`, never `db.begin()`.** sqlx's
`begin()` issues a plain `BEGIN`, which SQLite treats as *deferred*: the
transaction starts as a reader and only takes the write lock at its first
write. Most of ours read first — `books::delete` reads the title and the blob
paths before the row goes, upserts read the current row to decide whether the
write is needed — so they hold a read snapshot, and if any other connection
commits in the meantime the upgrade fails with `SQLITE_BUSY_SNAPSHOT` (517).

The `busy_timeout` in `connect_db` does **not** cover this: SQLite does not
invoke the busy handler for a snapshot conflict, because waiting cannot help —
the snapshot is already stale. `write_tx` issues `BEGIN IMMEDIATE`, taking the
write lock up front, where the busy handler does apply and waits out a busy
writer instead of failing.

This is not theoretical. Every upload spawns a **detached** enrichment task
that writes a page count and a cover path after the response goes out, so
"import a folder while a device syncs" is two writers by construction. The
symptom was a 500 on delete that appeared only on a loaded CI runner and never
locally; `server/tests/write_contention.rs` reproduces it deliberately.

Keep expensive work *outside* the transaction — `text_index` extracts the text
before it opens one, and `books::delete` unlinks blobs after the commit. With
`BEGIN IMMEDIATE` a transaction holds the write lock for its whole life, so a
slow one now blocks every other writer rather than just racing them.

## Data model

- **book** — title, subtitle, description, ISBN, publisher, year, page count,
  cover image path, spine style (JSON).
- **author**, **genre** — many-to-many with book.
- **book_file** — 0..n per book: format, path, size, content hash. A book can
  be physical-only, digital-only, or both. An audio part (`m4b`/`m4a`/`mp3`,
  migration 0043) also carries `duration_ms`, `track` (1-based order),
  `label` and `narrator`, all synced; a book's audiobook is its audio files
  ordered by `track`. The app adds an app-local `present` flag and a derived
  `audio_chapters` table (docs/AUDIOBOOKS.md §3).
- **physical_copy** — 0..n per book: location (room/shelf), condition, notes.
  **Synced** (plan 5 #4, second of three): LWW on `physical_copy.updated_at`.
  Unlike shelf, a copy has no owner of its own — it belongs to exactly one
  book, so visibility/edit rights derive entirely from that book's share
  rules (`server/src/access.rs::copy_access` delegates to `book_access`;
  `physical_copies.rs::visible_copies` reuses `books::access_predicate`
  joined on `book`). A copy can't change which book it belongs to on an
  update (rejected outright, not silently ignored).
- **loan** — per physical copy: borrower, loaned_at, returned_at. Loans are
  their own table so lending *history* comes for free. **Synced** (plan 5
  #4, third and last of the trio): LWW on `loan.updated_at` (the plan calls
  this "LWW on `returned_at`", but that field is nullable and can't order
  anything before a return happens — it's the field that actually changes,
  not the comparison key). No owner of its own, same as physical_copy —
  access derives from the loan's copy's book
  (`server/src/access.rs::loan_access` joins copy → book). `loaned_at` comes
  from the client at creation (a loan can predate this device's first sync)
  and, like `copy_id`, can't change on a later push. A loan is deleted only
  via its copy's `ON DELETE CASCADE` — no per-loan tombstone is emitted for
  that path; `DELETE /api/loans/{id}` exists for completeness but nothing
  in the app calls it today. **One open loan per copy** (migration 0028: a
  unique partial index on `copy_id WHERE returned_at IS NULL`). A loan
  describes a physical object changing hands, so the number of books that can
  be out is the number of copies that exist; before this the borrow-request
  path checked it but a push or a direct `PUT` could open a second loan on an
  already-lent copy. `loans::upsert` checks first so the answer names who has
  it rather than being a constraint violation, the app refuses the same thing
  locally (`PhysicalService.lendCopy`), and pushes send returns before new
  lends so lend → return → lend doesn't race its own history.
  `GET /api/loans/overview` is the console's copy-shaped view of the same data
  — one row per copy including the free ones, since "what can I lend?" is the
  question the sync-shaped `GET /api/loans` cannot answer.
- **shelf** + **shelf_book** — manual collections/panes with explicit book
  ordering, independent of genres. **Synced** (plan 5 #4): LWW on
  `shelf.updated_at`, membership replaced wholesale on push (the app always
  sends the full ordered list). Visible to whoever holds an all-scope share of
  the owner's library — there is no shelf-scoped share type. A shelf naming a
  book the receiving device doesn't hold yet drops that id from the local
  membership rather than failing (`server/src/shelves.rs::existing_book_ids`
  does the same server-side, since `shelf_book.book_id` has a foreign key).

  **Personal vs shared** (migration 0029 / app `shelves.is_personal`). A shelf
  is an opinion about how books group together, and on a shared library that
  opinion used to reach everyone. `personal = 1` keeps a shelf to its owner: it
  still syncs — theirs on every device they use — but `visible_shelves` refuses
  it to the share branch, so nobody else ever receives it. Every shelf that
  existed before this is public, and the app only asks the question when there
  is a server to share with.

  Whether *someone else's* shelf shows is the other half, and it is **app-local
  only** (`shelves.accepted`, alongside `shelves.owner_id` so the app can tell
  whose is whose). It says what one reader wants to see, so pushing it would
  let one person's "no thanks" hide a shelf for everyone. It is *nullable* on
  purpose: null means undecided and follows the `acceptSharedShelves`
  preference, while true/false is a per-shelf answer that survives later
  changes to that preference — with only two states, flipping the default back
  on would wipe out every individual no. `shelfIsShown` in
  `app/lib/data/shelf_service.dart` is the one place that rule lives;
  Preferences → *Shelves from others* is where it is exercised.

  **Smart shelves** (migration 0049 / app `shelves.rules`, schema 46). A shelf
  with `rules` fills itself; null is a shelf filled by hand. The rules are one
  JSON document (`app/lib/data/smart_rules.dart`), and
  `app/lib/data/book_predicates.dart` turns both them and the library's filters
  into SQL, so a filter and the rule saved from it cannot disagree. Matches are
  never stored: `shelf_book` stays empty and the app asks its own database.

  - *Always personal.* Rules read status, rating and finish dates, which differ
    per person, so a shared smart shelf would either show other books to each
    reader or give away whose rating filled it. App and server both force
    `personal`, and the server lists a smart shelf to its owner only.
  - *The server never evaluates rules.* It checks that they are a JSON object of
    at most 64 KiB and hands them back untouched. Any future list of shelves on
    the console, OPDS or KOReader must leave smart ones out rather than show
    them empty (none lists shelves today).
  - *Older apps never see them.* `/api/shelves` lists them only for `?smart=1`,
    and then all of them whatever the cursor, so an app that has just learned
    about them catches up. A push without a `rules` key leaves the stored rules
    alone. *Older servers never get them:* without the `smart_shelves`
    capability the app keeps the shelf unsent, and a pulled shelf without a
    `rules` key never replaces a smart one.
  - *Rules from a newer version* are kept word for word and written back. A shelf
    shows only the books that belong on it whatever the unknown rule means: with
    "all rules" that is none, and the shelf says it needs a newer Vellum; with
    "any rule" it is what the known rules find, with a note. A limit, or a `v`
    other than 1, together with something unknown shows none.
  - *Missing details.* A book without a page count is neither under nor over 300
    pages; a book in no series does pass "series is not Dune". A rule can name
    only shelves filled by hand, so rules cannot go in circles.

**A book's language** (migration 0050 / app `books.language`, schema 47). Library
data, so it is on the book row and in the book payload. A two-letter ISO 639 code
where there is one, else three; `language.rs` and `language.dart` hold the same
table and a test compares them. Never guessed from an ISBN.

  - *Null is "nobody has said", `''` is "none, on purpose".* A source fills null
    only. A push leaves the key out for null, and the server leaves its own
    alone when the key is absent or is no language it knows, so no older app can
    erase one; a pulled null never replaces one here either.
  - *EPUBs fill it quietly.* App and server each read the package file of the
    EPUBs they hold, at upload and once at start, without moving the book's
    clock: a new stamp would beat an edit another device has not sent yet, and a
    book shared read-only could not be pushed.
  - *Meeting a server that has it.* Books that did not change are in no delta, so
    the first pull after both ends are updated lists the whole library once.
    That it happened is a mark on the end of the stored cursor, and so is
    forgotten whenever the cursor is.

**Who added a book** (both). `book.owner_id` has always been server-side; what
was missing was a readable form of it, so a shared library's books all looked
alike. `BookDto.owner_name` is derived in SQL from `app_user` (display name,
falling back to email) exactly like `series` — so it follows a rename rather
than going stale — and the app caches it in the **app-local** `books.added_by`
at pull time, for a label on the book's page without a lookup per book. Never
pushed: it is the server's answer, and a client asserting it would be claiming
to know something it was only told. A pull that says *nothing* leaves the
cached name alone, since an older server and "nobody" are not the same thing.
The console has it as an optional *Added by* column, off by default.

**Granting access, and asking for it** (both). The share API has always been
per-book, per-tag or whole-library at viewer/editor; what was missing was a way
to *use* that. The console could only revoke, so the one way to give somebody
write access was an invitation — all-or-nothing — which is how a "read/write
member" ended up able to see everything and change nothing in particular. The
Shares page now grants: a person, a scope (whole library, a tag, or the books
ticked in the table), and read or read-and-write. A tick-list becomes one share
per book, because the API's `book` scope is a single id and a partial failure
is then reportable as partial rather than hidden behind a bulk endpoint.

The other direction is `POST /api/shares/request`: a reader asks the owner for
write access to one book, which grants nothing and simply notifies them —
permissions still appear exactly one way. It is book-scoped on purpose ("let me
fix this one book" is the request people actually have), and the app offers the
action wherever a book came from a server, because whether *this* account can
already edit *that* book is not something the app syncs. The server answers
that in a sentence: 400 "you can already edit this book".

**Notifications** (both, migration 0030). Lending is a conversation, and the
server only ever held its *state*: a request was pending, then it was approved.
Whoever pressed the button knew; the other person found out by opening the right
screen and noticing. `notification` is addressed to an account, so it is
per-user data in the same sense as `reading_progress` — keyed by `user_id`,
never on the book row — and **fetched rather than synced**, like borrow
requests, since a message to an account means nothing on a disconnected device.
`notifications::notify` is best-effort by design (it logs and returns rather
than failing its caller: an approved loan that could not be announced is still
an approved loan) and sends a second copy by email when, and only when, a
mailer is configured. In the app it is a bell on the library's bar that
renders **nothing at all** unless something is waiting — including on a server
too old to have the endpoint, which answers 404 and is treated as "nothing
here".

**Library health** (app, plan 5 #11) is Preferences → *Check library*: the database
and the file tree can diverge — a file deleted by hand, a partial restore, bytes
left by a failed import — and nothing detected any of it, while the shelf hid the
loss by drawing a generated spine. The scan reports six categories (missing file,
missing cover, orphan blob with the bytes it would reclaim, placement with no copy,
the same content attached twice to one book, and delete markers too old to matter
when there is no server) and is **read-only**: every repair is a separate, explicit
action, the destructive ones confirm first, and the scan is cancellable because it
stats every blob. Two deliberate non-findings: `.part` leftovers are swept at
startup and are not reported, and the same content on *two* books is legitimate
(an omnibus) rather than a duplicate.

**Loans chase people** (both, plan 5 #27). `loan` gains `due_at`,
`borrower_contact`, `notes` and `reminder_sent_at` — synced columns, because
`loan` has been a synced table since #4, which is exactly why that decision had to
come first. Lending offers **presets** (2 weeks / 1 month / pick a date / **no
date**) rather than a bare date picker: most lending is "a couple of weeks", and
"no date" has to be as easy as the rest or people invent a deadline they don't
mean. A null `due_at` is therefore a real arrangement, not missing data.

Everything about overdue-ness compares **local calendar days, not instants**: a
book due today must not read as overdue at 00:01 because the stored moment was
midnight UTC. The loans list sorts most-urgent-first (overdue, then by date, with
undated loans last) and badges the ones that need attention; *Copy a reminder*
puts a ready message on the clipboard rather than half-integrating a share sheet
that would fail on desktop. A reminder given today isn't repeated today, but one
given last week comes back for a book that is still out.

**Published rooms** (both, plan 5 #47) let a layout leave the device it was
built on. It is the one thing Vellum syncs as a **document rather than rows**,
and deliberately so: a room is a *composition*, and two devices that each moved
half the books have no meaningful row-level merge — last-write-wins would
interleave two arrangements into a third nobody made. So a publish is whole, with
a revision counter; a publish whose `base_revision` is stale gets a **409** and
the app asks the human (take theirs, or replace with mine). That is the same
reasoning that rejected field-level merge for books.

The document (`docs/LAYOUT_DOC.md`) carries **geometry only** — no titles,
authors or covers. That is what makes a shared room safe by construction rather
than by remembering to filter: a viewer resolves each `book_id` through normal
RBAC, and a book they may not see renders as an anonymous spine because there was
never anything else in the document to leak. The one denormalisation is
`width_m`/`height_m`, resolved at publish time, since a viewer who cannot read a
page count still has to draw the spine at the right thickness.

Sharing a room shares its *shape*. Making its books visible is a separate,
deliberate act: publish offers to collect them under a `Room: <name>` tag, and
that tag is shared through the ordinary group/share UI — book visibility rides
the RBAC that already exists instead of a second path to the same data. The share
scope `layout` is **viewer-only**; `editor` would mean two people dragging the
same shelf, which the document model has no answer for beyond the 409.

Applying a fetched room is **upsert-by-id then delete-what-is-missing**, so a
fetch is idempotent and a book someone took off the shelf actually disappears.
It never invents book rows — a placement whose book hasn't synced yet is skipped
and *counted*, so the app can say "3 books aren't on this device yet" instead of
looking like data loss — and a copy minted for a not-yet-synced `copy_id` is not
marked dirty, or the fetch would push the server's own data straight back.

**Borrow requests** (both, plan 5 #49) finish the lending workflow: someone
looking at your shared room could see the book they wanted and then had to leave
the app and text you. Now they ask, and an approval **creates the loan** the
physical side already models.

Four decisions carry it. **Visibility is the gate** — you may request a book you
can already see, so this adds no new way to learn what exists, and a book you
can't see answers 404. **Approve is atomic**: the loan is created and the request
closed in one transaction, because a request that looks decided with no loan
behind it is worse than no feature at all. **One live request per person per
book**, enforced by a partial unique index, so a refresh-happy requester can't
become a queue of identical rows in someone's inbox. And **anonymous viewers get
no button** — a public link has no account to hold a request, so the page says who
to ask instead of pretending.

Two smaller things worth knowing: approving a book whose copies are all out is
*refused* rather than double-lending one, and the request stays pending so the
owner can free a copy and approve later; and `requester_email` is denormalised so
the owner's list still reads correctly after an account is deleted — the same
reasoning as the audit log's `actor_email`.

**Rooms you can look at in a browser** (server/console, plan 5 #48) render a
published layout as inline SVG — shelf lines and one rectangle per book, pan and
zoom, hover for a title. No rendering dependency: a room is rectangles, and the
CSP forbids a CDN anyway.

The redaction is the point, and it is **structural**. The document is the same
bytes for every viewer and carries no titles; who may see which title is resolved
by a *separate* request (`/api/layouts/{id}/books`) filtered by the same access
predicate as `/api/books`. A spine with no entry there is drawn blank, and the
page says how many are blank and why. There is no filtering step anyone can
forget, because there was never anything to filter.

Public room links reuse `share_link` — `kind` now says `book` or `layout`, with a
CHECK that exactly one target is set — so expiry and revocation are the machinery
that already exists rather than a second kind of link with its own lifetime rules
to get wrong. Two deliberate choices: a room link **never consumes a use** (there
is nothing to download), and naming the books is an explicit **per-link**
`show_books` flag, off by default. The plan proposed inferring it from the owner
having tagged the room's books, but tagging books to share with a named member
must not silently publish their titles to anyone holding a URL; when the flag is
on, the titles shown are still exactly the room's `Room: <name>` tag.

**Reading in the browser** (server + console, plan 5 #33) makes a machine
without Vellum installed useful, and turns a share link from "here's a 40 MB
download" into "here's the chapter". One page serves both cases —
`/read/<book id>` signed in, `/r/<token>` for a link — and it works out which
from its own path.

**EPUB is rendered server-side into sanitised HTML.** The sanitiser is an
**allowlist, not a blocklist**: with a share link, markup somebody else uploaded
renders in your browser, and a blocklist is a list you get wrong once. Only known
elements survive, each with a known attribute set, so `on*` handlers,
`javascript:`/`data:` URLs and `<script>`/`<iframe>` bodies are gone before the
page ever sees them — the CSP forbids inline script as well, but a page that
depends on its CSP alone is one header away from being wrong. External `<img>`s
are dropped so opening a book can't phone home; the book's own images are served
out of its zip **only if they sniff as images**, and external links get
`noopener`.

**PDF is served as page images** through the existing sandboxed renderer,
generalised from "first page" to any page and cached under `pages/<file id>/`.
That was the plan's recommendation over vendoring ~1 MB of pdf.js, and it means
the reader needs no book-format code in the browser at all.

**Reading never consumes a share link.** `max_uses` counts *downloads* — the
one-time link exists so a file can be handed over once — so burning a use on a
page turn would destroy the link the moment someone opened the book. The public
landing page therefore offers "Read it here" *before* "Download", and a public
reader is told plainly that the file isn't theirs to take. Position is kept in
`localStorage` per browser and never touches #5's cross-device channel: a skim in
a browser must not overwrite where you actually are on your own devices.

**The console stopped loading the library** (console + server, plan 5 #35).
Search, sort and the tag/missing filters are now **query params the server
answers** — `?q=&sort=&dir=&tag=&missing=` on the paged `/api/books` — rather
than a filter run in the browser over whatever pages happened to be loaded. That
fixes a subtler bug than the DOM size: "no matches" used to mean "no matches in
the pages loaded so far", which is a different and much less useful statement.
Sort keys and directions are a **closed set** (they go straight into an ORDER BY),
every ordering ends in `b.id` so paging is stable, and nullable keys sort their
NULLs last in both directions — an unknown year is not year zero. The filters
apply only to the paged path: a delta pull must never be narrowed, or a client
loses rows forever as its cursor moves past them.

Three smaller things ride along. **Saved views** name a search + filters + sort +
columns and live in `localStorage`, like the density toggle — a browser
preference, not something to give a schema and a sync story. **Bulk metadata
fetch** got a cancel and per-item failures, because "3 failed" without naming
them is unactionable and a long run you cannot stop is one you learn not to
start; the cancel is checked *between* books, so it never leaves a half-applied
update. And the console's bearer token moved to `sessionStorage`, so a token
stolen through an XSS dies with the tab — defence in depth, not a fix for a known
hole.

The **activity log** (`VELLUM_AUDIT=1`) answers "who deleted that book?". A row
per mutation with actor, action, target and a short label — never a payload, or
the log becomes a second copy of the library with different access control. The
actor's email is denormalised so a row stays readable after the account is
deleted, which is exactly when you want to read it; it is master-only, keyset-
paged (an offset would skip rows as the trim runs underneath a reader), bounded
at 50,000 rows, and every write is best-effort: losing an audit row is small,
failing a user's delete because its log entry couldn't be written is not.

**OPDS grew a shape** (server, plan 5 #34). `/opds` was a flat acquisition feed,
which is unusable on e-ink past a few hundred books — the device downloads and
re-renders the whole thing to scroll. It is now a **navigation** feed (Recently
added / All / By author / By genre / By tag), every acquisition feed is **paged**
with `first`/`previous`/`next`/`last` and OpenSearch counts, and there is an
OpenSearch descriptor at `/opds/search.xml` so clients get a search box at all.
The old flat feed lives on as `/opds/all`, one hop from where it was, so an
existing bookmark still finds everything.

Three details. Feeds carry an **ETag** computed per *caller* from the count and
newest `updated_at` they can see — per-user because a share granted to one
account must not be served from another's cached feed — so an e-reader polling
hourly costs one aggregate query. `/opds/search` unions metadata matching with
**#32's content index** when the server has one, because an e-reader has one
search box and a reader who remembers a phrase shouldn't have to know which index
answers. And `/opds/v2` serves the same root as OPDS 2.0 JSON: the same
aggregation, a different serialisation, for newer clients.

**Content search** (server + app, plan 5 #32) is the one capability that is
genuinely better connected: indexing gigabytes of PDFs is not something a phone
should do, which makes this the strongest argument for running a server at all.
An opt-in `VELLUM_INDEX_TEXT=1` turns on a `book_text` + `book_text_fts` pair,
`GET /api/search` returns highlighted snippets with a book id and a page, and the
app's shelf search grows an **"In book contents"** tab — revealed by the
capability handshake, never by probing — whose hits open the reader *at that
page* without disturbing the saved position. Local search stays the default, so
offline the feature degrades to nothing rather than to an error.

Four decisions carry it. **The queue is the table**: a `book_text` row with
`status='pending'` *is* the work item, so a server killed mid-extraction resumes
exactly where it stopped and `reindex` is one UPDATE. **One sandbox, not two**:
PDF text tries pure-Rust `lopdf` first and falls back to `pdftotext`/`mutool`
through the *same* hardened shell-out as the cover renderer (L6) — a second,
weaker path would undo that hardening for exactly the files most likely to be
hostile. **Hits are RBAC-filtered by the same predicate as `/api/books`**, since
leaking the contents of a book someone cannot see exists is the worst failure
this feature could have. And **user text never reaches `MATCH` raw**: every run
of word characters becomes one quoted term, ANDed, with a prefix `*` on the last
— otherwise `foo AND` is a syntax error and `OR`/`NEAR` mean things nobody typed.

An EPUB's `page` is its **spine position**, not a page number: a reflowable book
has no pages, and claiming one would be a lie the reader can't act on. A scanned
PDF records `no_text`, which is a real outcome — there is no OCR, deliberately.

**Backups that can be trusted** (app, plan 5 #13). An archive now carries a
`manifest.json` with the drift schema version, counts, and a **SHA-256 per
entry**, and *Verify a backup* re-hashes everything without restoring — the only
way to learn a backup is bad before the moment you need it. (The manifest records
the schema version rather than an app version: that is the number which decides
whether a restored database opens at all, and it needs no extra platform plugin
to read.) Archives written before this verify as *readable but unchecked* rather
than being reported as fine.

**Scheduled backups run at app start**, not on a timer: a desktop app that is
open is one being used, and "back up if the last one is older than the interval"
needs no background service or new platform permission. Rotation keeps N and
deletes only files matching the `vellum-backup-<stamp>.zip` name it writes, sorted
**by name rather than mtime** — copying a backup folder to another drive rewrites
mtimes, and "keep 5" must never become "delete your other files". A failed run
leaves the schedule due.

**Encryption is optional and off by default.** A plain `.zip` opens in anything,
forever, with no software of ours, and that inspectability is worth keeping as the
default. When you do ask for it, the archive is sealed with AES-256-GCM under an
Argon2id-derived key, **chunked** at 1 MiB with a per-chunk nonce and MAC — a
single-message encryption would need the whole (possibly multi-gigabyte) library
in memory. Each chunk authenticates `header ‖ counter ‖ isLast`, so reordering,
splicing between backups and truncation are all detected rather than decrypting
into a shorter valid-looking archive. Nothing about the passphrase is stored, the
UI says so bluntly, and *scheduled* backups are always plain: encrypting them
unattended would mean storing the passphrase, which is the same as not encrypting
them.

**Finding a book, tidying a shelf, printing labels** (app, plan 5 #28) turns the
physical view from a map into a map with a "you are here". *Find my copy* on a
book resolves book → copy → placement → environment, opens that room, points the
camera at the book and pulses it once; with several copies placed it **asks
which**, naming the room and shelf, because a title in two rooms is exactly when
guessing is wrong. A search field in the room **dims** what doesn't match rather
than hiding it — a room with holes stops being a picture of your shelves.

*Tidy this shelf* re-packs the books resting on a shelf by author, title or
series, flush from its left end and around whatever divides it (uprights,
ornaments). If they would no longer all fit, nothing moves. The ordering falls
through to title and then placement id so a tidy is deterministic (a shelf that
reshuffles itself on every press looks broken), and missing values sort
**last**.

Labels print as **HTML, not PDF**: the browser's print dialog already knows about
paper sizes, margins and previews, and a PDF generator would mean a layout engine
of our own. Each label carries the room, the shelf, a book count, and a QR of
`vellum://shelf/<id>`. That link is read by **Vellum's own scanner**, not an OS
URL handler — registering a scheme means manifest work on four platforms and lets
any web page poke it, while the app already has a camera page from #16 and you
were going to open the app anyway. The link is printed as text too, so the
desktop (no camera) can paste it. *Save a picture of this room* captures exactly
the framing on screen, because framing is what the pan and zoom are for.

**Condition photos** (app, plan 5 #51) settle the other half of a loan: what the
book looked like when it left. A `copy_photos` table stores a caption, a timestamp
and a *path*; the bytes live under `photos/` in the data dir and ride backups.
Lending
offers "photograph its condition first" as an opt-in tick per loan (it matters for
a stranger, it is noise for a flatmate), and marking a return offers the shot again
from the snackbar, where it costs nothing to ignore.

Photos **sync with the copy** (plan 6 #4, migration 0024). They were app-local
until then, on the reasoning that photo blobs are the exact weight the catalogue
channel must not silently acquire — one photo outweighs the whole metadata
payload of a mid-sized library. That objection is answered by *how* they travel
rather than by not travelling: they use the blob pattern, a row then its bytes,
the same as covers and book files, so a metadata push still carries no images.

They are **library data, not personal data**: a photo hangs off a copy, and a
copy is visible to whoever the book is shared with — which is a real consequence,
since a photo of a copy is often a photo of a room, and the sheet that offers to
take one says so.

Deleting a copy still reads its photo rows *before* the transaction that clears
them and unlinks the blobs after it commits; a sweep that ran afterwards would
find no rows and leak every file.

**A copy's location is derived, not stored** (app, plan 5 #50).
`physical_copy.location` is free text typed once when the copy was added, while a
*placement* records where the book was last dragged to; they diverge the first time
a shelf is rearranged, and the detail page used to show the stale string
confidently. Now a placed copy displays its **room plus the shelf it stands on**,
computed from the placement (nearest labelled shelf below it that it horizontally
overlaps), and the free text is relabelled as a *note* for unplaced copies. The
derived string is never written back into the column — derived data stays derived,
the same rule spine colours follow.

**Series and volume tracking** (both, plan 5 #17) is the one Phase-4 addition that
**syncs**: a series is catalogue metadata the online sources supply, and a library
of trilogies sorted by title puts *The Two Towers* nowhere near *The Fellowship of
the Ring*. A `series` table plus `book.series_id` / `book.series_index` exist on
both sides (`server/migrations/0012`, drift v17, `schema_parity.rs`). Two choices
worth knowing: membership crosses the wire **by name**, so two devices that each
invented an id for "Dune" still converge (the rule authors and genres already
follow), and `series_index` is **REAL** so a novella can be 1.5 instead of lying
about where it sits.

`ShelfSort.series` orders by series name, then volume, then title, with
series-less books last. The detail page shows the book's place in its series and,
more usefully, the **gaps** — whole numbers missing between the volumes you own.
Only whole numbers are ever claimed missing: a fractional 2.5 is usually a novella
nobody intended to own, and inventing gaps would make the feature cry wolf.

**Reading insights** (app, plan 5 #19) exist because the app was already writing
a position on every page turn and throwing all of it away. A `reading_sessions`
table keeps the shape of it — **one row per sitting**, not per page turn — and
*Reading insights* in the drawer draws streaks, pages a day, a 12-week heat map,
books finished per month and the genre split of what you finish, with `CustomPaint`
rather than a charting dependency.

Sittings **sync to the account** (plan 6, migration 0023), so statistics span
every device you read on rather than telling each one a partial truth. They are
immutable facts, which makes the merge a union keyed by id: a sitting happened,
nothing about it is ever edited, and re-pushing one is the same fact arriving
twice rather than a duplicate row. Each carries the `device_id` it happened on,
so "where do I actually read" stays answerable.

Three details do the work. **Coalescing:** reopening a book within two minutes
extends the previous session instead of starting a new one, so a phone call
doesn't turn one evening into six sessions and make every average measure
interruptions. **Only time spent reading:** a sitting ends when the app leaves the
screen and begins again on return, and counts no more than ten minutes past the
last page turned or scrolled, so a book left open overnight is not nine hours
read. Listening is exempt: audio plays on with the screen off.
**Local-only, permanently:** this is behavioural data, it has no
sync channel and should never get one, it rides backups because those snapshot the
database file, and *Clear reading history* really deletes it.

**Reading goals** (v1.3.1) are two optional numbers, both off until someone sets
one: books finished this calendar year, and minutes read per day. They are set from
the Insights page and nowhere else, and they are **per device**, in
`AppSettingsStore` like the theme: no schema change, no sync. That is acceptable
for now because a goal is an intention rather than a fact. Nothing is lost if two
devices disagree, since the progress is always recomputed from the sittings and
finish dates, which do sync, so each device shows true progress against its own
target. The cost is retyping a number on a second device; moving them onto the
personal channel later is additive.

The arithmetic is pure (`reading_goals.dart`) and follows the rules the page
already had. A day is the *local* day a sitting **started** in, so a sitting past
midnight is not split. "Last 7 days" includes today. The year goal counts books
whose `finishedAt` falls in the year, once each. `finishedAt` is overwritten when a
book is finished again and cleared when it moves back out of finished, so a re-read
finished this year counts for this year (and a re-read still in progress does not
yet); the price is that an earlier year loses a book that has since been re-read,
which the monthly list already does too. Pace is `target * day-of-year /
days-in-year`, rounded down, so 1 January expects nothing and 31 December expects
the target; the page says "on pace", "N ahead" or "N behind" and, once the target
is met, only that it was reached.

**Per-book statistics** (v1.3.1) are a "Your reading" section on the book page,
present only once the book has a sitting: time spent, number of sittings, the days
of the first and last, and, only where they mean something, a pace and an estimated
time left. It is a `.watch()` on that book's sittings (`idx_reading_sessions_book`
already covers `book_id`, so no schema change), which is why it updates when a
sitting ends. The numbers reuse `ReadingStats`, so the pace here is the pace the
reader's counter uses.

**Month by month** (v1.3.2) is a page reached from Insights that reviews one
calendar month and steps through the others. It reuses the sitting-to-local-day
rule and the `finishedAt` rule of the goals, so a month's numbers agree with the
rest of the page, and its arithmetic is pure (`month_review.dart`). Only months
from the first recorded sitting to the current one can be reached, and the list
offers just those with a sitting (plus the current month, so there is always a place
to land). "Days read" is out of the days of the month, or of the days so far in the
current one. The comparison with the previous month is deliberately gentle and
fair: under 5% either way reads "about the same", otherwise a rounded percentage;
a previous month with nothing says so instead of dividing by zero; and a month still
in progress is weighed against the *same days* of the previous month ("than by this
point in October"), because setting nine days against thirty-one would read as a
shortfall that is only the calendar. Pages and time are compared separately, each
as one whole sentence per outcome, so a language can reorder it. The month's
calendar is a `HeatmapGrid`, and its weeks begin on the locale's first day of the
week.

**Exploring the insights** (v1.3.2) adds a range control and tappable days. The
range is *Default*, *Last 30 days*, *This year* or *All time*, and *Default* is the
page as it was (lifetime totals beside a 30-day chart), so the control changes
nothing for anyone who never touches it; the choice is kept per device in
`AppSettingsStore`, like the goals. It is a window on **the sittings and finish
dates, not a re-query**: `RangeFilter` (pure, `insights_range.dart`) trims the rows
already fetched by the same local-day rule used everywhere else. Following the
range: days read, the totals, the best day, pages a day (30 days, since 1 January,
or the whole history), when you read, where you read, and the finished-per-month,
genre and format lists. Deliberately **fixed**: streaks (a streak is a fact about
the whole history, and a "current streak" cut at 30 days would be a different
number), this week against last, the 12-week heat map (a fixed window by nature)
and the goals (a year and a day by definition); the page says so under the
control. A day on either heat map opens a sheet with that day's pages, time and
books, each of which opens its detail page.

The heat maps stay `CustomPaint` but are no longer silent (`HeatmapGrid`): each
day is its own semantics node with a spoken label and a tap action, the grid is one
tab stop with arrow keys moving a visible ring and Enter or Space opening the day,
and a tap resolves to the whole square under it, which is as large as the width
allows (up to 28 dp on the 12-week map, 44 dp on the month). A list fallback was
rejected: it would repeat 84 rows to say what 84 labelled nodes already say.

**The unit decides what is shown.** A PDF sitting records page numbers, which is what
`pageCount` describes. An EPUB sitting records the *chapter* it ended in, and the
database holds no chapter count, so "pages a minute" would be chapters a minute and
"pages left" would subtract a chapter number from a printed page count. Sittings
don't record the file they came from, so a book with any EPUB gets time and sittings
only, and pace and the estimate are for books whose files are all PDFs. The estimate
is labelled as one and, like the counter, is absent rather than invented when there
is no measured pace, no page count, no current page, or nothing left to read.

**Reading status, ratings and dates** (both, plan 5 #18) are `status`
(`unread`/`reading`/`finished`/`abandoned`/`reference`, plus `wishlist`), `rating`
(1–5), `startedAt`/`finishedAt` and `readCount`. In the app they are columns on the
book row; on the wire they are **personal data**, and they travel on the per-user
channel, never on the shared book payload.

That is not how this paragraph first imagined it. It said promoting them would be
"one server migration plus a parity update" — putting them on `book`. That was
written before the personal channel existed, and it is the wrong shape: a library
can be shared, and a rating or a "finished" is one person's judgement. On `book` it
would be published to, and overwritten by, everyone the library is shared with —
the mistake migration 0006 had already undone once. So the server keeps a
`book_status` row per `(user, book)` (migrations 0034 and 0038,
`server/src/personal.rs`), with `user_id` from the token and the same
`access_predicate()` join as the note, and the app gives these fields their own
dirty flag (`statusNeedsPush`) rather than the book's. Changing a status or a rating
never moves the book's sync clock.

**Two clocks, one row.** The status and its dates share `statusUpdatedAt`: they are
one act, and a "finished" without its finish date would be half a fact. The rating
has its own, `ratingUpdatedAt`. One clock for all five was the obvious design and is
wrong in both directions: rating a book on a tablet that missed the phone's
"finished" would publish the tablet's "unread" as the newest status, and changing
the status there would publish "unrated" over the phone's stars. A device that has
never rated a book sends no rating clock, and so says nothing about the rating. A
rating removed is a dated null.

The merge (`merge_status` on the server, `mergeStatus` in the app — the same rules,
so the two never disagree) is last-write-wins on each clock, with two refinements:

- **A guess yields to a choice.** The one automatic transition (below) is marked
  `inferred`. A device that has been offline since the book was finished elsewhere
  still thinks it unread, so opening it says "reading" — with a *newer* clock than
  the finish. An inferred status therefore never replaces a chosen one that says
  something (anything but `unread`), and a chosen one replaces a guess whichever is
  newer. The app sends the flag on push, merges with it on pull, and adopts the
  server's answer to a push, so a stale guess is corrected even when it reaches the
  server before the finish does.
- **The read count only grows**: the merge keeps the larger, not the newer. It
  counts finishes and nothing lowers it, so a stale device's later "abandoned" must
  not take back a finish it never heard of. Two devices that each mark the same
  reading finished offline count it **once** — almost always the truth, since it is
  one person. A genuine second reading finished on two devices without a sync in
  between also counts once; nothing on the wire tells those apart, and summing
  would double-count the common case instead.

**Upgrades in either order.** A server row written before 0038 has no rating clock,
which means *unknown*, not unrated: any dated rating fills it, and a device pulling
it keeps its own. App v39 queues every rated book once, so ratings made before the
upgrade are published; 0038 re-stamps every row so devices pull them again and
re-queue any rating a pre-0038 server silently dropped. An app older than 0038
sends no rating keys and cannot clear one. An app against a server without
`book_status` asks for the capability before pushing and keeps its flags until the
server has it; a 404 on the list is "not supported yet", as for every personal
endpoint.

**Visibility.** A status is pushed only for a book the server already has (its own
push has gone through) and that is neither trashed nor kept on this device. A 404
then means the book is gone or no longer shared: the flag is cleared and the status
stays here, rather than failing every sync for good. A book that stops being shared
stops returning your status on it; deleting the book or the account deletes the
rows by cascade.

The rule is that **the app never decides for you**. Exactly one transition is
automatic: opening an unread book makes it `reading` (unambiguous and reversible).
Reaching the end *offers* "Mark as finished" instead of assuming it — someone who
skims the last chapter has not finished the book. Finishing stamps `finishedAt` and
counts a re-read; moving back out of `finished` clears the date so the two can't
disagree. Status is a facet next to the genre filter (both are predicates on the
same single shelf query). An imported reading history (Goodreads and the like) is
queued like any other change, so it reaches your other devices too.

**Up next** (both) is one ordered list per person of the books they mean to read.
It is personal, so it is a table of its own on the per-user channel: `up_next` in
the app (schema 44) and on the server (migration 0048, `server/src/personal.rs`),
synced with *Books* like the status.

- **One row per book, each with a sort key.** The key is a short text that sorts
  between its neighbours' (`app/lib/data/sort_key.dart`), so moving a book writes
  that book's row and no other, and two devices that move different books both get
  their way. A list sent whole, or numbered places, would let the last device to
  sync undo the other's order. Two devices can pick the same key for two books;
  the book id then decides, the same way everywhere, and the next move between them
  spreads them out.
- **A removal is a flag on the row**, not a missing row, and it keeps the key. That
  is what lets the later of "removed here" and "moved there" win on one clock,
  whichever syncs first, and what lets *Undo* put a book back in its place.
- **Finishing a book takes it off; starting one does not.** Only the device where
  it was finished removes it, and the removal then syncs as itself. Pulling a
  "finished" removes nothing, or it would fight someone who undid that to read the
  book again.
- Trashed and wishlist books keep their row and are left out of the list. A merge
  gives the duplicate's place to the book that stays, unless that has its own.

**Reader comfort** (app, plan 5 #23) is one persisted `ReaderSettings` shared by
both readers, because theme, measure and distraction-free mode mean the same thing
in either. The format-specific halves differ for a reason: an EPUB is reflowable,
so it gets typeface, size, line spacing and line length; a PDF is a rendered page,
so its only levers are fit (width/page) and **night mode**, applied as a colour
matrix that inverts luminance while pulling toward a warm near-black — a naive
`1 - x` invert turns photographs into negatives. The PDF reader also gains in-book
text search with match navigation and a go-to-page field. These controls set the
*book's* type; the surrounding UI keeps following the system text scale.

**Two pages side by side** (PDF, `page_spreads.dart`) is a per-device setting: one
page (the default), two, or automatic, plus "First page is a cover". Pages are paired
by *number* alone, never by size, so a landscape page does not shift every pair after
it and the pairs match the printed book. *Automatic* goes by the window, not the room
the viewer has, so hiding the toolbar or opening a keyboard cannot flip it: half the
window must be at least 480 logical pixels, and pairing must not cost a page more than
30% of the size it would have alone. It works in both modes, through pdfrx's
`layoutPages`.

What is saved is still **one page number**, and the rule is what keeps devices from
pushing each other back and forth: the page turned to is the left one of the pair, but
a place that arrives from elsewhere (one page at a time, or KOReader) stands as it came
for as long as its pair is up, even when it is the right-hand page. The one exception is
the end: with the last page in view the place is the last page, so the book reads as
finished. Turning a tablet upright from there saves nothing until a page is turned.
Sittings record the same number, so page counts match what one page at a time gives.

With two pages up, up to six are drawn ahead instead of three. They are drawn at the
scale they are shown at rather than pdfrx's fixed 200 dpi, which keeps the memory about
that of single pages on a dense screen and well under it on an ordinary one.

EPUB position is stored as one **global fraction** across the book plus the 1-based
chapter, and reopening splits it back into "chapter N, this far down" — closing
plan 4 §E15's in-chapter scroll restore. The chapter index is authoritative if the
two ever disagree.

**Annotations** (app, plan 5 #22) are bookmarks, highlights and notes, all in one
`annotations` table discriminated by `kind` — they differ only in which fields
they carry.

They **sync to the account** (plan 6, migration 0023), and along exactly the line
this section predicted while they were still app-local: their own table and their
own endpoint, never a column on the book row. `readerNotes` went the same way, as
a `book_note` row keyed by `(user, book)` rather than the column it is in the app.
The rule that shapes all of it is that a library can be shared, so every one of
these tables is keyed by a `user_id` taken from the token — my highlights in a
book you lent me are not yours to read. See `server/src/personal.rs`.

Position is stored as **versioned JSON** (`annotation_locator.dart`) because the
two formats are not equally trustworthy. A PDF locator is objective: a page plus a
character range in the *PDF's own* extracted text, via `pdfrx`. An EPUB locator is
not — its offsets index this app's plain-text extraction of a chapter
(`EpubChapter.plainText`), so they are only as stable as that function, which is
exactly what the version number exists to migrate. Every text annotation therefore
also stores the quoted passage, and re-finding one is **quote-first**: the stored
offsets are used only if the text there still matches, otherwise the nearest
occurrence of the quote wins. A highlight that moves slightly beats one that
points confidently at the wrong sentence. Annotations can be **exported as
Markdown** per book or library-wide — a highlight nobody can get out of the app is
a highlight held hostage.

**App-local-only columns on `book`** (deliberately *not* synced): reading state
(progress/page/last-read), **reader notes**, and **`source_metadata`** (a JSON
snapshot of the online-library data a book was imported with, behind *revert to
library defaults*). See **Adding & editing books**. (Historical note: an early
migration, `0002`, added the three reading-state columns to the *server* table
by mistake; migration `0006` drops them again, since reading state must stay on
the device. Reader notes and `source_metadata` were never on the server.)

**Optional cross-device reading position.** The rule above stands — the `book`
row still carries no reading state either way — but a reader who owns the same
book on phone and desktop wants "resume where I left off" to follow them, so
there is now a *separate* channel for exactly that (plan 5 #5). Its shape is
what keeps it from re-opening the settled question:

- Its own server table, `reading_progress` (migration `0011`), keyed
  `(book_id, user_id, device_id)`. Per-device rows mean **no conflict
  resolution at all**: a device only ever writes its own row and reads the
  others, so LWW never enters the picture. `user_id` comes from the token, so
  one user's reading is invisible to everyone else on a shared library.
- **Opt-in, default off** (Preferences → *Sync reading position*), because it
  publishes reading behaviour rather than catalogue data. Switching it on
  queues the positions already on the device; switching it off deletes this
  device's rows from the server and clears the local cache.
- The app **offers**, never adopts: opening a book whose other device is
  further ahead asks "you were on page 214 on desktop — go there?". A silent
  merge would be worse than the prompt. The offer only appears when the units
  match (PDF pages vs EPUB chapters), since converting between them would land
  the reader somewhere plausible and wrong.
- Other devices' rows are cached in the app-local `remote_reading_positions`
  table so the prompt works offline. `readerNotes` and `sourceMetadata` get no
  channel, opt-in or otherwise.
- **KOReader feeds the same channel** (v1.6.3, `server/src/koreader.rs`,
  migration 0042). The server speaks KOReader's kosync protocol under
  `/koreader`, authenticated by an app password made for it (the stored key is
  `sha256(md5(secret))`). KOReader's report is kept verbatim in
  `koreader_progress` — its xpointer has to go back byte for byte — and
  mirrored into `reading_progress` as device `koreader:<id>` for each book the
  reporter can see whose file has that partial-MD5 digest. The app needs no
  change to show it. **And back** (migration 0045, per app password, on for new
  KOReader passwords and off for those that predate it): when the app's own
  newest row for a book holding that file is strictly newer than KOReader's
  latest report, the GET answers with it in KOReader's form — a PDF's page, or
  `/body/DocFragment[N]` for an EPUB, the chapter's *start*. That is the
  coarsest xpointer crengine resolves and valid in any rendering; an invented
  deeper one that fails to resolve sends KOReader to the book's first page, so
  the in-chapter scroll is dropped. Chapter N maps to a fragment by walking the
  spine (`blobs::epub_docfragments`): crengine makes a fragment for every
  itemref with a manifest item, the app skips one whose file is missing. Only
  app rows count (never a mirrored `koreader:` row), and a book holding both a
  PDF and an EPUB is skipped, since the app's one `page` per book is ambiguous
  there.

The two schemas are kept in sync by hand, so `server/tests/schema_parity.rs`
pins the column list of every synced table (`book`, `author`, `book_author`,
`genre`, `book_genre`, `book_file`, `shelf`, `shelf_book`, `physical_copy`,
`loan`) and fails if the
server migrations drift from it — a prompt to update
`app/lib/data/database.dart` too.

**Deletion tombstones carry a `kind`** (`deletion.kind` server-side,
`local_deletions.kind` app-side; both default `'book'`, and now also carry
`'shelf'`, `'copy'`, and `'loan'`): one shared mechanism for every synced
entity's deletes rather than a table per entity. Adding `kind` was
additive — an app predating it only ever reads `book_id`/`deleted_at` and
looks the id up in its own `books` table, so a non-book tombstone (e.g. a
deleted shelf or copy) is a harmless no-op there.

**App-local-only tables** for the physical bookshelf layouts (also never
synced — a per-device arrangement of a real room, all lengths in **metres**):

- **physical_environment** — a room/"library" (name, sort order).
- **physical_shelf** — a flat resting surface as two points `(x1,y1)-(x2,y2)`
  in an environment; horizontal in practice, but two points allow angling later.
- **book_placement** — one physical copy placed at `(x, y)` (bottom-left) with a
  `rotation` (0 = spine up, 90 = lying flat) and optional per-placement
  `width`/`height` overrides. It references a **physical_copy**, so dropping a
  title in creates a copy and the same title can be placed several times. See
  **Physical bookshelf layouts**.

## Spine rendering

No API on the internet serves spine images, so Vellum **generates** spines:
pick spine colours, render the title in a vertical typeface, and vary spine
height/thickness by page count. Uniform, good-looking shelves for every book.
The generated style is stored per-book (JSON) so users can tweak it later.

> **Implementation note.** A cover-less book gets its colour from a
> **title-hash palette** (`spine_style.dart`). A book *with* cover art draws
> its spine from the cover image itself (a shaded vertical slice) — or, behind
> the **spine artwork preference** (Preferences → shelf, spine mode only), as a
> generated spine in the cover's **dominant colour**, extracted once per cover
> (`cover_color.dart`, saturation-weighted histogram) and cached in the
> spine-style JSON; existing covers are backfilled at startup. The extracted
> colour is cosmetic and device-derivable, so it never bumps the sync clock.

## Physical bookshelf layouts

The **Physical** tab (a bottom-nav destination on the home page) manages
to-scale arrangements of physical books, as a lightweight "Tetris" — an idea
that stays intentionally simple and data-driven so it's easy to extend.

- **Model.** An *environment* (room) holds *shelves* and *placements*; see
  **Data model**. Everything is metric; the view is a **front elevation** (X
  right, Y up).
- **Sizing.** A book's spine thickness comes from its page count via a **size
  preset** (mm-per-page + optional binding allowance), calibrated against a real
  book: a 367-page B5 softcover is 21 mm → **17.48 pages/mm** (~0.057 mm/page,
  no cover base). Presets (mass-market, trade, A5, B5, hardcover, A4) also set
  the trim **height**; both dimensions fall back to that default curve and are
  **overridable** per placement (the `format` key + width/height overrides live
  on `book_placement`). Width is computed **live** from `book.pageCount`, so
  editing the page count (in the detail sheet) updates every un-overridden
  placement immediately; a book with no page count uses a fixed default until
  one is set. See `physical_metrics.dart`.
- **Look.** Books render with the **same `SpineFace`** the digital shelf uses —
  a slice of the cover image if there is one, else the generated spine — so a
  book looks the same in both views. A flat (rotated) book is that spine turned
  a quarter-turn.
- **Interaction (no physics engine).** Pinch / scroll to zoom, drag empty space
  to pan. Drag a book and on release it **settles**: its bottom drops to the
  highest shelf or book-top beneath it (within its horizontal span), then it's
  nudged sideways out of any overlap — a simple packing heuristic, not a
  rigid-body sim. Removing or moving a book runs a **gravity pass** so any book
  left unsupported **falls** onto the next surface below (stacks collapse).
  Releasing a book in empty space with **no shelf beneath it takes it off the
  shelf** (removes the placement). Tap to select (toolbar:
  **open** the book to read it, rotate 90°, resize, remove); `Esc` deselects.
  **Long-press (touch) or right-click (desktop)** opens a context menu with the
  same actions plus *reset size*. **Shelves** can be dragged to move, and
  right-click/long-press to edit (endpoints/label) or delete. A help button and
  a persistent tip surface these gestures.
- **Undo.** One gesture or menu action is one step, gravity included. A step is
  the room's rows before and after it (`room_history.dart`), not an inverse
  operation, so a new action only has to run inside
  `layout.recordStep(environmentId, () async { … })`; a step inside a step is
  part of it, and the whole step is one transaction. Going back restores a
  removed copy under its own id with its loans and photos, withdraws the
  tombstone and marks the rows for pushing: a server that already deleted the
  copy takes that push as its return. Rows that are gone since (a book deleted
  on another device) are left out, and the room settles again. The history lives
  in memory, per open room; photo files of removed copies are unlinked only when
  nothing can bring them back. The backdrop photo is not part of it.
- **Reference, not inventory.** A placement is just “this copy sits here” for
  visualisation; it isn't concrete copy-tracking. Dropping a title in mints a
  fresh `physical_copy`, and the same title can be placed several times.
- **Local-only layout, synced copies.** The environment/shelf/placement
  tables never touch the server — a per-device view of a real room. The
  `physical_copy` row a placement mints is a real physical object, though,
  so (plan 5 #4) it syncs like any other copy; only its throwaway *placement*
  stays local. Removing a placement deletes its copy through
  `PhysicalService.deletePhysicalCopy` — the one path that also clears any
  loan history and records a tombstone, rather than `layout_repository.dart`
  deleting the row itself. The canvas and its gesture/settle logic live in
  `lib/physical/`.

**Decorations** (`room_prop.dart`, drawn in `prop_art.dart`) belong on a shelf,
on the wall or on the floor, and `PropPlace` decides everything else about them:

- Only what stands on a **shelf** is a thing to books: they go round it, and it
  falls and rides a dragged shelf as they do. What hangs on the **wall** stays
  where it is let go, and what stands on the **floor** slides along the floor
  line. Neither ever moves a book.
- Wall and floor pieces are painted by `RoomPainter`, before the shelves, so
  furniture stands in front of them; "bring in front" lifts one over the books.
  Hit-testing follows the same three layers (`PropLayer`).
- They are drawn in code from one colour. Null in `room_props.color` (schema 45,
  app-local) means the theme's, which is what everything placed before had; a
  colour goes on the made part of the thing, and leaves, flames and paper then
  take their own. A new piece is saved with its kind's `natural` colour, so a
  null is an older ornament or somebody's choice, and is never filled in.
- Published rooms list wall and floor pieces apart from the rest, so an app that
  doesn't know them can't take them for boxes (docs/LAYOUT_DOC.md).
- `PropKind` names are stored and published: add kinds, never rename one.

## Metadata fetching

The app and the server ask the same free catalogues, several at once, none of
which needs a key (`app/lib/data/metadata.dart` and `library_catalogues.dart`;
`server/src/metadata.rs` and `catalogues.rs`):

- **By ISBN**, first round: Open Library's edition record and search index,
  Google Books, and the national library of the country the ISBN was issued in
  (Germany, France, Spain, Italy, Poland, the Netherlands, Sweden, Norway,
  Japan; swisscovery for Romania and Moldova). If none knows it, the ISBN-10
  form and every other library. Once one has answered, the rest get 1.2 s more.
- **The answers are checked against each other** (`combineLookups`): a record of
  another ISBN is dropped, the title most catalogues give wins, and blanks are
  filled only from records that agree. A match whose record carries no ISBN is
  marked unconfirmed, and the scanner says so.
- **By words**: Open Library and Google Books together, the closest match first;
  the libraries only when those two have next to nothing.
- **No answer at all is an error, not "not found"**, so a scan made offline can
  be tried again. The server's search answers 502 then.
- **Covers**: the result's own, then the one Open Library has under the ISBN,
  then the other catalogues'. What is not a picture, or is Google's "no cover"
  card, is not used.

**The server fetches only from a list of hosts** (`server/src/outbound.rs`). A
search result travels through the browser and comes back to
`POST /api/books/from-search` with cover addresses in it, and what they point at
is stored and served. So a cover may come only from the cover hosts, a redirect
is followed only to a known host, and answers are limited in size. A new
catalogue has to be added to that list, and one with covers to the console's
Content-Security-Policy too (`CONSOLE_CSP`).

Google Books is read through its older public feed: the JSON API's daily
allowance without a key is zero now. The Library of Congress (plain http only)
and the libraries behind a "prove you are human" page, Romania's among them, are
left out.

Match by ISBN when available (Android gets barcode scanning), otherwise
title/author search with a user-facing "pick the right edition" step. A search
that finds nothing, or that nobody answers, lets you create a custom book
instead.

Metadata is also filled in **automatically**, without picking an edition:

- **From the file** — uploading a PDF reads its page tree (via `lopdf`, off the
  async runtime) and sets `page_count` — the digital copy is ground truth, so it
  overrides any online guess. Its **first page is rendered as the cover** (see
  below) and takes precedence over an online cover — the book's own art beats a
  generic thumbnail. The file *name* is parsed for the common
  `Author(s) - Title-Publisher (Year)` download convention: authors (when the
  book has none), publisher, and year fill the empty fields, and the title is
  tidied while it's still the raw file name — so the online lookup below then
  searches a clean title instead of the whole file name (which is why
  year/author previously came back empty).
- **From the ISBN or the title** — `POST /api/books/{id}/enrich` looks the book
  up by its ISBN when it has one, otherwise by its title (plus its first author,
  if any), where only a result with the same title is taken. It fills only the
  *empty* fields —
  author, year, publisher, ISBN, pages, description, cover, genres — never
  overwriting what the user set, and short-circuiting the network call when
  nothing is missing. For the cover it **prefers the PDF's first page** and only
  fetches an online cover when the book has no PDF to render. The console calls it
  after *Create book* and after a file upload, and offers it in bulk (*Fetch
  metadata*) and from the detail view. A miss leaves the book untouched.
- **Proposing before saving** — `POST /api/metadata/analyze` runs the file-name
  parse and one online search and returns the *merged* proposal without saving,
  so the console's Add-book form can show it for review/editing. It's the only
  metadata call that creates nothing.

## Adding & editing books

**The main screen is a bookcase**: the shelf fills the window, and everything
that isn't a book is on one bar above it (`LibraryBar`), in one row where there
is room and two where there isn't. The menu opens over the shelf on a narrow
window; on a wide one ☰ stands it beside the shelf until its own button hides it
(`menuShown`), and what is left of the window is laid out by the width it really
has. Hidden is the default, and there are no other panels. The books are drawn slightly larger or smaller (`shelfScaleFor`) so
that whole rows fit; the scale comes from the window and not the space left at
the moment, so the keyboard or the now-playing strip doesn't resize the books.
A book's page and the insights keep their actions on the same kind of bar
(`widgets/page_bar.dart`).

**At the start of the first shelf** (plan 5 #25) stand *Continue reading* (up to
three, most recently read first, cover out, with progress), *Continue listening*,
*Up next* (the first three of that list, cover out) and *Recently added*, each named
on the board. The name of *Up next* opens the whole list, where it is put in order;
a book already standing in one of the first two is not shown there again. The library carries on along the
same shelf where there is room, and starts on the next one on a phone. In the
list view, which has no shelf, they are a strip above it. *Recently added* is
left out below twelve books, when the newest are in plain sight anyway. It is
derived from the same `LibraryView` the shelf itself draws, never a second set of
queries, so it narrows with the active filters instead of contradicting the list
underneath, is left out during a search, and collapses to nothing when there is nothing
to show. A book at 98% or more counts as finished and drops off.

**First run** (plan 5 #41) opens a three-card sheet — get your books in (folder /
scan / one at a time), connect a server (optional, skippable forever), set up a
room — which is dismissible in every direction and marked seen the moment it
opens, so swiping it away is never punished by it returning. Every empty state
(shelf, no-search-match, physical tab, loans) carries one line of what-to-do-next
copy **and** a primary action.

**Sample books** are the way to see a populated shelf without owning anything yet:
"Try sample books" on the first card, "Try it with a few sample books" on the empty
shelf, and a row in Settings. Four public-domain Standard Ebooks EPUBs are bundled
(`app/assets/samples/`, ~2.4 MB, no network) and go through the ordinary
`FolderImportService` path, so hashing, covers and the duplicate check are the
import's own and a second press adds nothing. **No schema change:** they sit on a
"Samples" shelf and are marked `syncExcluded` — the existing device-only switch — so
connecting a server later never publishes them (and the shelf's `needsPush` is
cleared, since its only members are device-only). A sample is recognised for removal
by file hash *and* `syncExcluded`, so a user's own copy of the same EPUB is never
swept up. Removal (Settings, or "Remove" on the confirmation snack bar) deletes the
books outright, with no tombstone, and the shelf if it is still empty.

**Android background sync, shortcuts and a widget** (app, plan 5 #40) close the
gap on a phone, where the library used to be stale every time you picked it up.

**The policy is the feature.** How often, under what conditions, and when to give
up are pure Dart in `BackgroundSyncPolicy` and unit-tested; WorkManager only
decides *when* to ask. **Wi-Fi and charging are constraints, not preferences** —
syncing can mean downloading book files, and doing that on someone's mobile data
or last 8% is how an app gets uninstalled; syncing by hand ignores both. It is
**off by default**, because a local-first app already works without it, so the
only thing background sync can do to someone who didn't ask for it is drain their
phone. Backoff doubles from 30 minutes and **caps at six hours**, so a phone that
was offline for a week doesn't come back owing four days of waiting, and a clock
that moved backwards reads as "due" rather than stalling the schedule forever.

The headless callback is marked `vm:entry-point` — without it the release build
schedules a task whose Dart entry has been tree-shaken away, and the failure is
invisible until someone's phone quietly stops syncing. It opens its own database
and **always closes it**, since a background isolate holding the lock is what the
foreground app would trip over.

**Launcher shortcuts** (Scan / Continue / Add) route through the same
`MethodChannel` as #20's share intents — both answer "what did the user tap to
get here?" — and land on the same destinations the in-app actions use rather than
becoming parallel entry points. The **widget** reads a snapshot the app pushed
and never touches the database: a launcher process opening the app's SQLite file
would be a second writer to a store the app assumes it owns alone, and a locked
database is a much worse failure than a widget showing yesterday's book. Stale is
the intended failure mode.

**Room realism** (app, plan 5 #29) turns the physical view from a diagram into
something recognisable as *your* room. Three parts, all app-local.

A **backdrop photo** per room, with an opacity slider and a **two-point
calibration**: you mark a length you can measure — a door, a shelf, the whole
wall — and say what it really is, which gives metres per pixel. Two points
rather than one number because nobody knows their phone's focal length. A
degenerate calibration (zero pixels, zero metres) is **rejected rather than
clamped**: a wrong scale doesn't throw, it just draws the room at the wrong size
while looking authoritative. An uncalibrated photo is still drawn, at a
centimetre per pixel, so it can be seen while being lined up. Replacing the photo
clears the calibration, because the scale belonged to the old image's pixels.

**Furniture is a `kind` on `physical_shelves`**, not a second table: a bookcase
side panel is geometrically a shelf that books don't rest on, and the only real
difference is one predicate — `holdsBooks`, which both `settle` and the gravity
pass consult, so a book can never come to rest on a divider. An unknown kind
read from a newer version's row falls back to `shelf`, because treating it as
furniture would drop the books resting on it to the floor.

A **measure tool** (drag for a distance, shown in cm under a metre and metres
above) and a **fill estimate** per shelf — "42 cm of 90 cm used · 48 cm free" —
computed from the *same* `PhysicalMetrics` curve the drawing uses, so the number
and the picture can't disagree. A flat book counts its height along the shelf,
not its spine; an overfull shelf says so rather than sitting quietly at a full
bar; and "does this fit?" allows a millimetre of slack, because shelves are
measured by hand.

The backdrop is **never published**: #47's layout document is geometry only, and
a photo of someone's home is exactly what must not ride a share link. It rides
backups instead, like condition photos.

**A shelf from a photo** (`lib/physical/photo/`) checks a shelf against the
library, or makes a room of it. Both work on a `SeenPhoto`: shelves in the
photo's own coordinates, each with its books from left to right. Two things make
one: the text recogniser on the device (`shelf_reader.dart`), and, if somebody
has named a model for the reader's *Ask* and presses the button, a model that can
see (`shelf_model.dart`).

- **A match is only settled when it is safe.** Spines are badly read and look
  alike, and nobody checks what looks settled. `spine_match.dart` therefore asks
  whenever a title is short with other words beside it, is somebody's name, or
  fits a second book nearly as well; the question shows the piece of the photo.
  Most of the misses are print the recogniser could not read, not matching, so
  loosening the matcher buys wrong books, not more books.
- **A room says what to look for, and that only makes questions.** Half a title
  or an author's name, when it points at one book the room has there and nobody
  saw, becomes "Is this …?" (`SpineMatcher.askAbout`). The room may be out of
  date, which is why somebody is checking it, so this never settles a match.
- **"Not seen in the photo" is never "missing".** Less than half of the spines
  are read on an ordinary photo.
- **The model gets the photo and a fixed question, nothing about the library.**
  The copy sent is upright, at most 2048 px, and without EXIF; redirects are not
  followed. The answer is data from a stranger: shapes checked, numbers clamped,
  counts and lengths capped. Matching happens on the device either way.
- **Metres come from the books**: the distance between neighbours whose page
  counts are known. Typing the bookcase's width wins over that. A book nobody
  recognised leaves its place empty.
- **Applying a plan uses the copies there are** (`copiesFor`): one that stands
  nowhere, then one in the room being replaced, then one in another room, and
  only then a new one. `placeBook` always adds a copy, which would double a
  library here. A lent copy is never used. Replacing a room keeps the copies.
- **Replacing is one undo step, and it reaches outside the room**: books may
  come from another room, or from none. `recordStep(bringing:)` names the copies
  that existed before, so that going back returns them instead of deleting them
  with their placements. The photo behind the room is not part of the step.

**Localization scaffolding** (app, plan 5 #38) is `flutter_localizations` +
`gen_l10n`, an `l10n.yaml`, and `lib/l10n/app_en.arb`. **English is the only
locale, and the scaffolding is the deliverable** — the point is that every string
added from here on has somewhere to go, because retrofitting i18n after another
twenty features is materially harder than doing it now.

Three decisions. The generated classes go to **`lib/l10n/gen/` and are
committed**, not hidden in `.dart_tool`: they are greppable and reviewable like
any other source, and CI regenerates them and fails on a diff, so a message added
to the ARB without re-running `gen-l10n` is caught in review rather than silently
leaving the string hardcoded. Migration is **incremental, one feature area per
commit** (the shelf and the add-book flow first), and `tool/check_l10n.sh` guards
only the files already listed as migrated — a repo-wide rule would be noise for
the ninety per cent that hasn't moved, and adding a file to that list is the last
step of migrating it. Plurals are **ICU**: the app used to build
`'$n issue${n == 1 ? '' : 's'}'` by hand, which no other language survives, and
that pattern is the reason this item exists at all.

`nullable-getter: false` means `L10n.of(context)` throws rather than returning
null — so a widget test that pumps a page without the delegates fails loudly
instead of rendering an app with no words in it.

**Finding and merging duplicates** (app, plan 5 #21b) exists because a library
grown by bulk import will contain them. *Find duplicates* in the drawer compares
three ways, and the ordering is the safety property: an identical **file hash** or
**ISBN** is certain, while a **fuzzy title** match (normalised, token-sorted,
within a small edit distance, and only when the authors agree) is offered as a
suggestion. Merging is never automatic — it opens a side-by-side dialog where the
user picks which book survives and, per disagreeing field, which value to keep.
The merge itself moves files, physical copies (with their placements and loan
history), shelf memberships, authors and genres onto the survivor in one
transaction, keeps the further-along reading position, and **tombstones** the
loser so the merge propagates instead of the duplicate returning on the next
pull. What moved is logged and shown, because the operation can't be undone.

**Books opened or shared from another app** (Android, plan 5 #20) arrive through
`VIEW` / `SEND` / `SEND_MULTIPLE` intent filters. A small `MethodChannel` in
`MainActivity.kt` does the one thing that has to happen natively: it **copies each
`content://` stream into the app's cache before handing Dart a path**, because
such a URI is only readable while the granting intent lives. One file opens the
add-book form pre-filled; several go to the import wizard's review list. Both
cold start (the share launched the app) and warm resume (it was already running)
are handled.

**Scanning ISBN barcodes** (app, plan 5 #16) is the fast path for physical books:
the *Scan* button on the shelf opens a live camera that keeps scanning — a shelf
is dozens of books, so each accepted barcode adds a book and slides onto a strip
with an **Undo** rather than interrupting with a dialog. Barcodes are validated
before any lookup (EAN-13 check digit, a 978/979 Bookland prefix, `979-0` sheet
music excluded), because a camera pointed at a room finds plenty of non-book
EAN-13s and a "not found" for each would feel broken. A book already in the
library is **flagged, not blocked** (owning two copies is legitimate), reusing the
folder importer's duplicate classifier. No camera, or a denied permission, leaves
a manual ISBN field driving exactly the same path — which is also how desktop
uses it.

**Reading a cover** (`lib/add_book/cover/`) is for books with no barcode, or one
that no catalogue knows. The text recogniser (ML Kit on Android in the full
flavour, `tesseract` on a desktop that has it) gives lines with boxes;
`readCoverText` guesses title, author and any printed ISBN from their size and
wording. A guess is often a letter or a line off, so it is never saved as it is:
it fills the add-book form, and `MetadataService.searchByCover` asks with less and
less of it and puts first the books whose title and author are printed on the
cover. The scanned ISBN, if there was one, stays with whatever is added.

**Bulk folder import** (app, plan 5 #15) is the on-ramp for someone arriving with
an existing folder of downloads: *Import a folder* in the drawer recurses for
PDFs and EPUBs and then shows a **dry run** — one row per file with the title and
author parsed from its name, a status (**new** · **already here** · **possible
duplicate** · **unreadable**), and an edit button. Nothing is written until the
user presses Import.

- The file-name parser (`app/lib/import/filename_metadata.dart`) is a port of the
  server's `metadata::parse_filename`, rule for rule, so the same folder imported
  in the app and through the console produces the same books. It can't call the
  server's copy: import has to work with no server at all.
- Duplicate detection runs during the scan, which is why the scan hashes every
  file: an identical **sha256** is certain and decides on its own; a matching
  ISBN or title+author only *suggests* — the row is deselected but visible and
  re-selectable. A false "duplicate" would silently lose a book, so nothing is
  ever skipped without being shown.
- Online lookups are a **separate, resumable pass** after the import, one request
  at a time, and default off above ~50 books. So importing 500 books doesn't
  depend on 500 network calls, and a cancelled or offline enrichment simply
  continues next time (it skips books that already have a description).
- Each file goes through the atomic import path (#14) and each row is
  independent: one failure is reported and the run continues.
- A folder can optionally be **watched**: on launch (only — no filesystem watcher,
  no background service) Vellum offers to review new files found in it.

The console's Add-book dialog is a small **editable metadata form** (title,
authors, year, pages, publisher, ISBN, description):

- **Attach a file** (drag-and-drop or picker) and the form **auto-fills** from
  `analyze` — the file name parsed and merged with one online lookup.
- **Look up online** searches by whatever's typed and lists editions to pick
  from, filling the form from the chosen one.
- **Create book** posts the (possibly edited) form to `from-search`, so authors,
  genres and a cover are stored alongside the plain fields; the attached file is
  uploaded straight after, which sets the real page count and renders the cover
  from the PDF's first page (overriding the online one). Typing just a title
  still works — everything else fills in.

Uploads are validated by their **magic bytes** — a real `%PDF`, an EPUB zip, or
an image for covers — not just the file extension. This is enforced on the
**server** (`blobs.rs` sniffs the leading bytes and rejects a mismatch: book
files must be PDF/EPUB, covers must be JPEG/PNG/GIF/WebP, and a cover's stored
extension comes from the sniffed type), not only in the console/app clients, so
the API can't be tricked by a renamed file.

Once a book exists you can edit its **title, subtitle, year, and description**,
and change its **cover**. On both the app and the console the cover shows and is
**clickable** — hover reveals a *Change cover* affordance (a cover-less book is
a clickable placeholder); clicking picks a new image. The cover can also come
from the **first (full) page of an attached PDF**, rendered with `pdfrx` — done
automatically whenever a PDF lands on a cover-less book (including books
**pulled from the server**), and available any time from the app's edit sheet.

The server binary links **no** PDF library of its own (that would be at odds with
the single-binary server). Its first-page cover rendering — now the **preferred**
cover source for any book that has a PDF — is instead a best-effort **shell-out**
to whatever PDF CLI the host happens to have — `pdftoppm`, `pdftocairo`,
`mutool`, or `gs` — tried in turn, and simply skipped if none is installed (in
which case the online cover stands). The **app also renders on pull and pushes
back** (higher-fidelity `pdfrx`, and it reaches books the server couldn't
render); the server-side render just means a console-only workflow isn't
cover-less while waiting for an app to sync. (The app pull writing covers back is
one place a pull writes to the server.)

Two things stay **on the device only** and are never synced to a server:

- **Reader notes** — a personal per-book notes field.
- **Revert to library defaults** — books added from an online library keep a
  `source_metadata` snapshot of their original title/year/description/cover, so
  edits can be rolled back to the source. Hand-made custom books have no
  snapshot, so they offer no revert.

## CSV export

The app writes the CSV its own importer reads (`import/csv_export.dart`), with
the console export's column names where the console has them; extra columns the
importer ignores come last. UTF-8 with a byte-order mark, for Excel. Trash and
private notes are left out unless ticked.

Two rules make export then import lossless, and the importer knows both:

- a list cell holding a semicolon is split on semicolons only, so a name with a
  comma ("King, Jr.;") stays one name;
- a text cell starting with `=`, `+`, `-` or `@` gets a `'` in front, so a
  spreadsheet does not run it, and the importer takes it off again. The
  console's export and import do the same.

## All highlights and notes

One page lists every highlight, note, bookmark and private book note
(`reader/annotations/highlights_page.dart`); pen marks have no words and stay
with their book. Trashed books are left out, bookmarks start switched off. The
books are read apart from the annotations and compared, so a page turn does not
rebuild the list. Opening a mark is a look, not reading: both readers leave the
saved place alone until you move on from there.

## Added reading fonts

`.ttf`/`.otf` files the reader adds are copied to `<data dir>/fonts`, grouped by
the family their `name` table gives, and handed to the engine with `FontLoader`
(`reader/user_fonts.dart`). A font that is missing or damaged when a book opens
is dropped for the default, with a message; opening never depends on it. Web
fonts are refused.

They are device-local and never synced. Backups include them, as they do other
app-local files (room photos, the profile photo). A restore of an archive with
no fonts folder keeps the ones on the device, since older archives never had it.

## Places in an EPUB

A reading position and a bookmark are scroll fractions. A search match, a
highlight, a `#id` link and the sentence being read aloud are places in the
chapter's *text*, and a share of the text is not a share of the page's height.
Those are looked up in the laid-out chapter (`textTop` in
`reader/epub_selection.dart`), in both layouts.

## Build order & status

1. ✅ Flutter desktop app: add a book (online search **or** a hand-made custom
   book for PDFs not in any library), edit details/cover, drag-and-drop file
   uploads with format validation, personal reader notes, shelf view.
2. ✅ Shelf UI — generated spines, packing into rows, pull-out open animation,
   spine/cover display toggle, spine-artwork preference (cover slice /
   dominant colour), wallpapers.
3. ✅ Metadata fetch on add.
4. ✅ PDF reader (`pdfrx`) with saved reading position. EPUB reader
   (chapter-at-a-time, in-house parser) with resume-by-chapter.
5. ✅ Physical copies: locations + loan tracking (lend / return / history).
6. ⏳ Android build, barcode scanning. **Not started** — desktop polish first.
7. 🚧 Rust server + sync (connected mode), OPDS feed. In place: accounts, RBAC,
   groups, sharing, public links, blob storage, OPDS, and a web admin console,
   with API integration tests. The app logs in and syncs **both ways** —
   metadata, covers, files, and (plan 5 #4) custom shelves, physical copies,
   and loan history — one-tap (pull then push) plus a quiet auto-sync at
   launch, and manages sharing on-device. Sync is **last-write-wins by
   `updated_at`** with **delete tombstones** (below); plan 5 #4's Option A
   is now fully done. Remaining: real-time updates and the Android side.
8. ✅ Backup: export the whole library (database snapshot + covers + files) to
   one `.zip` from Preferences; restore replaces the library and restarts the
   app. The safety net for standalone (serverless) installs.

## Sync roadmap (connected mode)

The connected-mode roadmap below is essentially complete; the app does a
two-way sync of metadata, covers, and files.

**Conflict handling & deletes.** A pull compares each book's server `updated_at`
against the local row and only overwrites when the server copy is strictly
newer (a missing server timestamp falls back to overwriting), so a local edit
isn't clobbered before it's pushed. Reading state, `reader_notes`, and
`source_metadata` are app-local and never bump `updated_at`, so merely reading a
book can't win the next push over a genuine remote edit. A push sends the local
`updated_at`; the server applies it only when strictly newer than the stored one
(and skips a byte-for-byte no-op entirely), so a stale push can't clobber a
newer console edit. Deletes propagate through tombstones: the server keeps a
`deletion` table (exposed at `GET /api/deletions`, cleared on any upsert of that
id) and the app keeps a local `local_deletions` table; a pull applies the
server's tombstones, a push sends the app's. The app-local `local_deletions`
table is **not** part of the server schema.

**Decision: row-level LWW is the final conflict model.** Field-level merge was
considered and rejected (July 2026) as disproportionate for a personal
library: on divergence the server is the ground truth (pull overwrites only
when the server row is strictly newer), and an authorized client push wins
only when its row is strictly newer than the server's. Concurrent edits to
*different fields* of the same book on two devices resolve to the newer whole
row — acceptable at this scale. Remaining polish is live updates
(websocket/long-poll), not merging.

**Syncing is one tap (and automatic).** The server page's primary action is
**Sync** — a pull followed by a push under a single re-entrancy guard — with
the one-directional Pull/Push kept under *Advanced*. The app also runs a
quiet best-effort sync at launch whenever a server is connected: offline is
normal for a local-first app, so failures stay silent (except an expired
session, which drops to the sign-in screen); a snackbar appears only when
something actually changed.

**Delta pull & the clock-skew caveat.** A pull is incremental: it sends the last
**server-issued** cursor (`GET /api/books?cursor=<ts>` returns
`{ server_now, books }`, and `GET /api/deletions?since=<ts>`), so only rows
changed since the previous pull cross the wire. Because the cursor is the
*server's* own clock echoed back, device wall-clock skew no longer affects which
rows a pull selects; the per-row `updated_at` compare stays only as a tiebreaker.
The filter is `>=` (SQLite timestamps are second-resolution, so `>` could skip a
row edited in the cursor's own second) and the small overlap is deduped locally.
A book made newly **visible** by a *share* doesn't change its `updated_at`, and
must not: that is the last-write-wins clock, and moving it would overwrite edits
other devices haven't sent. So the delta lists of books, copies, loans, copy
photos and shelves also return rows whose share was made, or which were put in a
shared tag (`book_group_item.added_at`, migration 0046), since the cursor
(`books::changed_since`). The app still clears the cursor on each login (and
disconnect), making the first pull of a session a full one, which covers the
cases nothing records: an account made an owner, or a server older than 0046.

**Batched push.** Push sends metadata for up to 200 dirty books per
`POST /api/books:batch` instead of one `PUT /api/books/{id}` each, so the first
sync of a large library costs a handful of round trips rather than one per book.
The batch is *not* one transaction: each item reports its own outcome
(`updated` / `skipped_older` / `error`) through the same per-book `SyncIssue`
model, so one rejected book can't roll back the rest. It runs only when the
server advertises `batch_push` in `GET /api/capabilities`; a single-book push,
an older server, or a failing batch call all fall back to per-book PUTs, which
the server's unchanged-data guard makes a cheap no-op for anything the batch
already applied. Covers and files still transfer per book.

1. ✅ **Server blob storage** — upload/download endpoints for cover images and
   book files (filesystem-backed, `VELLUM_DATA_DIR`), access-checked like the
   book they belong to.
2. ✅ **App: pull covers & files** — a pull downloads each book's cover *and* its
   digital files (deduped by content hash), so synced books show real art and
   open in the reader. Covers the app derives from a PDF's first page are pushed
   back so the server shows them too.
3. ✅ **App: push** — upload local books (and their covers) to the server via an
   id-preserving `PUT /api/books/{id}` upsert, making the sync two-way.
4. ✅ **App: manage groups & shares** — a Sharing screen over the group, share,
   and public-link endpoints (create a group, add books, share the library /
   a group / a book with a user, mint and revoke public links).
5. ✅ **OPDS feed** — `/opds` serves an OPDS acquisition catalog (HTTP Basic
   auth) so third-party e-readers can browse and download books.
6. ✅ **Web admin console** — server-hosted spreadsheet-like UI at `/` to manage
   books, tags/groups (bulk), deletions, and public links with expiry +
   one-time download; friendly public landing page at `/p/{token}`. Scales with
   search, sort, tag/missing filters, column + density options, inline and bulk
   edits, CSV/JSON export, CSV import, and keyboard nav.

## Repo layout

```
Vellum/
├── DESIGN.md      # this file
├── app/           # Flutter app (desktop + Android)
└── server/        # Rust server (axum + sqlx + SQLite)
```
