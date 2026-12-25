# Changelog

Notable changes to Vellum. Dates are the release date; the format loosely
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [semantic versioning](https://semver.org/).

---

## Unreleased

### Fixed

- Reading a shelf photo with a model says so when the server refuses your key,
  instead of saying it cannot be reached.

---

## v1.6.3 — 2026-12-25

Shelves that fill themselves, a list of what to read next, and a room made from a
photo of your bookcase. *Up next*, smart shelves and languages sync once the
server is on this version too.

### Added

- **Up next.** A list of the books you want to read, in your own order. The first
  ones stand on the first shelf, after *Continue reading*; press *Up next* to see
  them all and move them about. Add a book from its page or from a selection.
  Finishing a book takes it off, and you can undo that. The list follows you
  between devices, once the server is updated too, and in a shared library
  everyone has their own.
- **Smart shelves** that fill themselves. Choose rules, such as unread, in
  Romanian and under 300 pages, or save the filters you are using as a shelf. They
  sync to your own devices, once the server is updated too, and are never shared.
- **Books have a language**, taken from the EPUB or the catalogue when it says.
  Change it under *Edit details*, filter the library by it, or use it as a rule in
  a smart shelf. It syncs once the server is updated too.
- **18 new decorations for your rooms**: a sleeping cat, lamps, a globe, a radio
  and more for the shelves, pictures, bunting and a clock for the wall, an
  armchair, a step stool and a tall plant for the floor. The first six are
  redrawn.
- Every decoration can have its own colour and size.
- Rooms shared with you show their decorations.
- **Photograph a shelf** to see which of its books are in your library, which are
  not, and which the room expects but the photo does not show. The photo is read
  on the device, where small or blurred titles are often missed. On a computer
  this needs Tesseract installed.
- **Make a room from a photo of your bookcase**: the shelves, and the books it
  recognised in their places. A preview beside the photo lets you correct it
  first.
- If you have set up a model that can look at pictures, under *Ask a model* in the
  reader, it can read the photo instead. The screen says where the photo goes.
- **Undo and redo in rooms**, with buttons or Ctrl+Z and Ctrl+Y. A removed book
  comes back with its loans and photos.
- *Room contents* lists every book and decoration. Choose a book to select it,
  with the keyboard too.
- **All your highlights and notes on one page**, from every book, with search and
  filters by kind and colour. Copy them, or export what is shown.
- **Export your books to a CSV file**: all of them, the ones you selected, or the
  ones on screen. Vellum can import the file again.
- **Your own fonts for reading EPUBs.** Add .ttf or .otf files in the reader's
  options. Backups include them.
- **PDFs can show two pages side by side**, always or only when the window is wide
  enough. The first page can stand alone as a cover.

### Fixed

- **Rooms:** books and shelves can be dragged by finger, and pinching over a
  selected book no longer moves or deletes it. Piles stay together when a shelf
  is moved, edited or tidied. Editing a bookcase keeps its shelves, names and
  printed labels.
- Rooms: removing a lent book asks first and says who has it, shelf names are
  readable on dark walls, sizes are round numbers, making a shelf longer at its
  left end leaves the books where they are, and large rooms zoom more smoothly.
- A stocktake shows who has a book you lent instead of calling it missing, and can
  take in a book that is on the shelf but not on the map. *Remove from map* keeps
  the copy with its loans and photos, as it always said; it used to delete them.
- Rooms fetched from the server keep their bookcases together.
- The console's CSV export no longer lets a title that starts with `=` run as a
  formula in a spreadsheet.
- PDFs read page by page: keys, page jumps, bookmarks and search results go to the
  right page, and one key press turns one page.
- Page Down in a scrolling PDF no longer skips lines.
- EPUBs read page by page: search results, highlights and reading aloud open on the
  right page, and links within a chapter work.
- A change to a reading status, a rating, *Up next*, a highlight, a note, a shelf,
  a copy or a loan is sent to the server soon after, like changes to books.
- The sliders in the reader's options keep their labels readable at large text
  sizes.

---

## v1.6.2 — 2026-12-25

Far more books are found when you scan or search, a cover can stand in for a
barcode, and about fifty bugs are gone.

### Added

- **A menu that can stay.** On a wide window ☰ stands the menu beside the shelf,
  and a small button at its top hides it again. Vellum remembers which you chose.
- **Read the cover.** For a book with no barcode, or one nobody knows: take a
  picture of the front, and Vellum reads the title and author off it and searches
  with them. The picture is read on the device. On a computer it needs Tesseract
  installed.
- A scanned book that is not found can be added by hand from the scanner, and
  keeps its ISBN.
- **Books from more countries are found.** A scan or a search now also asks the
  national libraries of Germany, France, Spain, Italy, Poland, the Netherlands,
  Sweden and Norway, plus swisscovery and Japan's openBD. The answers are checked
  against each other, and what one leaves blank another fills in. The
  server's own lookup does the same.

### Changed

- **The bar is at the top,** on the main window, a book's page and Insights, and
  under the header in the web console.
- A book's page shows its cover alone, without the spine beside it.
- Covers under *Continue reading* are no longer cropped, with your page along
  the foot.
- *On paper or on screen* in Insights counts every finished book: paper copies
  too, and books you have no copy of.

### Fixed

- Google Books had stopped answering, so most books Open Library does not have
  were "not found", many Romanian ones among them.
- A book scanned while offline can be scanned again, instead of counting as
  not found.
- Old nine-digit numbers (SBN) are accepted.
- Android: translating on the device and recognising a text's language failed in
  release builds.
- The author typed in *Add a book* now counts in the search.
- *Fetch metadata* in the console uses a book's ISBN when it has one, and no
  longer takes details from a book with another title.
- The console shows covers beside search results, and says when no catalogue
  could be reached.
- The server downloads covers only from the book catalogues, never from an
  address a client sends.
- Google's grey "image not available" card is no longer saved as a cover.
- An audiobook in several files counts as one book in *On paper or on screen*,
  not one per file.
- The mouse's forward button, and Alt+Right, return to a book you just left.
- The year card shows its bar per month again, and the player's play button its
  icon: both were drawn in the colour behind them.
- On older Android phones, no grey strip behind the clock on the shelf and a
  book's page.
- **"Remove every book from this device" keeps the server's books.** Emptying the
  trash afterwards, or waiting 30 days, deleted the whole library from the
  server too. The next sync you ask for now brings your library back.
- **Sync no longer loses what you wrote.** A private note could be replaced by an
  older one from the server, and an edit made while a sync was running was
  neither sent nor kept.
- Merging duplicates keeps both books' notes and the duplicate's rating, reading
  status and series, and its loans, highlights and photos stay on your other
  devices.
- Switches that are off under *What syncs* also hold for automatic syncs, and
  *Remove from server* no longer removes your loans or highlights from this
  device.
- A file, cover or highlight that failed to download is asked for again at the
  next sync. The first sync after this update is a full one, to fetch what was
  missed.
- Importing a book by several people lists it under each of them.
- Loans are due on the right day after the clocks go forward.
- A backup cut short no longer counts as one of the backups to keep.
- **EPUB highlights keep the words you selected.** Further into a chapter, a
  highlight, a note, *Look up* and *Translate* could take the words next to them.
- A book with both a PDF and an EPUB opens each one where you left it.
- Closing an EPUB right after scrolling, or while it scrolls by itself, no
  longer loses your place, and opening a search result leaves your bookmark
  alone until you turn a page.
- **Reading time counts reading.** It stops when the app leaves the screen, or
  ten minutes after the last page turn or scroll. Sittings also say which device
  they were on, and *time left* in a PDF is no longer thrown off by EPUBs.
- Some EPUBs that refused to open now do. Search and read aloud understand
  accented letters, curly quotes and dashes the book writes as codes, and the
  file's internal title is not drawn as the first line of a chapter.
- Dragging an audiobook's slider back after the end no longer starts the sound
  while the player shows it as stopped.
- Keyboard shortcuts work again after leaving the search box, Escape right after
  typing clears the search, and a phone's keyboard stays away when you come back
  from a book you found.
- Unticking the reminder when lending a book is respected.
- Long lists of shelves and genres scroll, and shelf names stay readable on a
  phone with large text.
- If a sync removes the book you have open, its page says so and offers a way
  back, and removed books leave the selection.
- An empty status filter says what is empty instead of claiming the library is.
- Room sizes and series volumes accept `1,5` as well as `1.5`.
- **Rooms:** books in the trash are hidden and come back to their place when
  restored. Tidying goes around dividers, a book laid flat stays on its shelf, a
  thicker book moves its neighbours along, and ornaments fall with the books when
  their shelf goes. Where there is no room, nothing moves and the app says why.
- The room's book picker still shows books while you type.
- **Removing a person from the server keeps their books.** Their books, tags,
  shared shelves and rooms become yours; they used to be deleted.
- **Server backups include photos of copies and profile photos**, and the
  deployment guide says how to restore one.
- **Sharing a tag shares only what is yours to share.** It could pass on
  somebody else's books, with the right to edit them.
- A book can no longer be pointed at another book's cover, and nobody can
  change the caption of someone else's copy photo.
- Newly shared books, and audio added to a book, reach your other devices at the
  next sync instead of the next sign-in.
- Marking a book returned in the console keeps its due date, contact and notes.
- Console imports: more than 1,000 rows are all checked for duplicates, folders
  can be imported over plain http, and Goodreads ISBNs are read correctly.
- Reading apps on the catalogue (OPDS) can page through searches and open
  authors and genres with a slash in the name.
- The server reads the text of EPUBs with escaped file names or character codes,
  so search and reading in the browser no longer miss chapters.
- After a password reset the old password stops working everywhere at once, and
  invitations and resets need eight characters, as signing up does.
- Sending a book with a long title in, say, Japanese works, pressing *Load more*
  twice lists books once, and approving a request twice lends one copy.

---

## v1.6.1 — 2026-12-24

A new look for the app and the web console, with your books taking up nearly
the whole window.

### Added

- **Three themes.** Vellum (the new default), Dusk and Spore, each in light and
  dark, in *Preferences → Appearance*. A colour you had already picked is kept,
  and the colours are still there below the themes.
- **Title typefaces.** Book titles in a warm serif, a blackletter or plain.
- **A wall that matches the theme**, as a fourth wallpaper.
- **The same themes in the web console.** *Appearance*, at the top right,
  picks theme, light or dark, and title typeface for that browser. Shared-book,
  invitation and reading-room pages follow it.

### Changed

- **The main window is all shelf.** Search, shelves, filters, sorting, grouping,
  scanning and *Add book* are on one slim bar along the bottom, at every window
  size. The side menu is behind ☰ again, and nothing floats over your books.
- **Books in progress stand on the shelf.** *Continue reading*, *Continue
  listening* and *Recently added* are the start of the first shelf now, covers
  out, and scroll away with it.
- **Whole shelves.** Books are sized a little up or down so rows fit the window
  without the last one being cut in half.
- **A new book page.** The book stands on a shelf board, spine and cover
  together, with everything about it in view on a wide window. Its actions are on
  the bottom bar. A book no longer opens in a pane beside the shelf.
- **Reading insights on one page,** ruled like a ledger instead of split into
  cards, with dates and a scale on the pages-a-day chart.
- **A denser web console.** The sidebar is gone: its four groups are menus along
  the top, the book table has the whole width, and search, filters and the
  current page's actions are on a bar along the bottom. On a phone the groups
  fold into one Menu button.

### Fixed

- **Preferences squeezed on wide windows.** The settings now use the space beside
  the section list.
- **Who can see your reading.** Insights and *My notes* said they never leave
  the device. They do sync if you connect a server, where only you can see them,
  and now say so.
- Double-clicking a title or year in the console's table edits it again, and a
  search that finds nothing no longer says the library is empty.
- Server: updated the email, JSON and URL libraries for published security fixes.

### Maintenance

- Built with Flutter 3.50.1.
- Zooming the physical room is smoother on Android.

---

## v1.6.0 — 2026-11-20

Vellum in Romanian, KOReader in both directions, and audiobooks that don't
fill your phone.

### Added

- **Romanian.** The whole app, its Android shortcuts and widget, and the Linux
  menu entry. Choose the language in *Preferences → Appearance → Language*, or
  let it follow the system. Want Vellum in your language? See
  `docs/TRANSLATING.md`.
- **KOReader both ways.** When you last read a book in the Vellum app,
  KOReader's *Pull progress* now takes you there: the exact page of a PDF, the
  start of the chapter in an EPUB. On for new KOReader app passwords; switch it
  on for existing ones in the console's *App passwords* list.
- **Audiobooks download when you listen.** Syncing brings an audiobook's
  details and your place in it, not gigabytes of audio. *Listen* downloads the
  part you're in first and starts as soon as it arrives; an interrupted
  download picks up where it stopped. On Android, *Download audiobooks on Wi-Fi
  only* is on by default, with *Download anyway* for one book. *Remove
  download* frees the space, and *Data and backups* shows how much audiobooks
  use. Backups leave audio out unless you switch it in.
- **A side pane on wide screens.** At 1200 px and wider, a book opens next to
  the shelf instead of on its own page.
- **Paged EPUB:** pages glide when they turn (not with *remove animations*),
  self-scroll turns pages on a timer, and on Android the volume keys can turn
  pages in both readers (*Reading options*, off by default).
- **Windows media controls** for audiobooks: the media overlay, media keys and
  the lock screen.
- **The home-screen widget shows a reading and a listening book** at 4×2, each
  opening its own; at 4×1 it shows the most recent.
- **Server: `VELLUM_BASE_PATH`** for running behind a reverse proxy under a
  path, with nginx and Caddy examples in `docs/DEPLOYMENT.md`.

### Changed

- Read aloud pauses for a call or another app's audio, and when headphones are
  unplugged. It and an audiobook never talk over each other.
- Dates and numbers follow your system's region: `20/11/2026` in the UK,
  `11/20/2026` in the US, `20.11.2026` in Romanian.
- A large library no longer flashes *Your shelf is empty* for a moment at
  start-up.
- A room's backdrop photo is decoded at screen size, not the camera's.

### Fixed

- Tapping a link near the edge of a paged EPUB no longer also turns the page.
- Reading and listening sessions cut short by the app being closed are now
  finished and counted.
- The console no longer trims spaces from passwords, so two-factor setup works
  with a password that starts or ends with one.
- KOReader positions in books whose spine lists an item the app skips land on
  the right chapter.

### Maintenance

- Tests that failed under load were made reliable; their real cause was
  SQLite waiting on the disk.
- Release downloads no longer include a stray Docker build record.

---

## v1.5.3 — 2026-11-20

Audiobooks, read aloud, and a library that is easier to find your way around.

### Added

- **Audiobooks.** Import an `.m4b`, or a folder of `.mp3` files (`CD1`/`CD2`
  folders join up), and it becomes a book with its chapters, narrator and
  cover. Press *Listen* on the book page.
  - **The player:** play and pause, back and forward 30 s, chapters, speed
    from 0.5× to 3× (remembered per book, pitch kept) and a sleep timer that
    fades out, including *end of chapter*.
  - **It keeps playing in the background,** with controls in the notification,
    on the lock screen and on Bluetooth buttons; on Linux, the desktop's media
    controls. A small *now playing* bar takes you back to the player.
  - **On the shelf:** an *Audiobooks* filter, a headphones badge, and spines as
    thick as the book is long. *Continue listening* sits under *Continue
    reading*, and the home-screen widget shows whichever you did last.
  - **In Insights:** a Reading/Listening switch. Listening has its own time,
    streaks and heat map and never counts as pages read.
  - **Synced** through your server: the audio, and where you are in it, per
    device. Older apps and servers ignore audiobooks.
  - On Linux the player needs `libmpv`: the `.deb` installs it, and with the
    AppImage install `libmpv2` yourself (Ubuntu, Debian). Without it
    everything but playback works.
- **Read aloud.** Both readers can read the book to you, a sentence at a time,
  turning pages as they go. Speed and voice are in the reader's settings, and
  Ctrl+Shift+R starts and stops it. Uses your device's own voices; on Linux,
  `speech-dispatcher`.
- **Preferences in sections** — Appearance, Shelf, Sync and server,
  Notifications, Data and backups — with a search box that finds a setting and
  takes you to it.
- **Group the shelf** by author, series or genre, with a header per group that
  folds away. In spines, covers and the list.

### Changed

- **The physical room pans smoothly.** Panning no longer redraws every book
  (about 3.7× quicker in a 400-book room) and zooming is quicker too. Spine
  titles' shadows are drawn once and reused.
- The system bars hide only in the readers, so Android no longer shows the
  *Viewing full screen* hint on the shelf.
- Sync errors say what went wrong (server unreachable, timed out, signed out,
  a certificate problem) instead of showing the raw error.

### Fixed

- Paged EPUB reading no longer gets stuck in a chapter with a picture.
- Sample books no longer make every sync report *1 issue*.
- The home-screen widget updates when your progress changes, not only after a
  sync.
- Shelf chips are no longer cut off at large text sizes.

### Maintenance

- Server: `lettre` 0.11.24 for RUSTSEC-2026-0560 to 0565.
- Flutter stays on 3.47.9: 3.50.0 crashes on Linux desktops whose keyring is
  locked. The move is ready and waits for a fixed 3.50.x.

---

## v1.3.6 — 2026-11-13

Pages you can turn, room on a tablet, and a safer server.

### Added

- **Paged EPUB reading.** Switch an EPUB from *Scrolled* to *Paged* and turn
  pages with a tap on either side, a swipe, the arrow keys, Page Up/Down or
  Space. A page never cuts a line in half, and your place is kept when you
  switch modes, resize the window or change the text size.
- **Tablet and wide-window layouts.** A navigation rail on medium widths, a
  permanent menu on wide ones, a two-column book page, and lists and settings
  at a readable width. Phones are unchanged.
- **Two-factor sign-in.** Turn it on from the console's account security page
  with any authenticator app; you get ten one-time recovery codes. The app asks
  for the code when you sign in. App passwords keep working without a code —
  that is what they are for.
- **KOReader progress sync.** Point KOReader's *Custom sync server* at
  `https://<your server>/koreader` and log in with an app password made for
  KOReader. Its position shows up in the app like any other device's. See
  `docs/DEPLOYMENT.md`.
- **Signed links for covers and downloads** in the console: short-lived,
  per-file and per-person, so no session token ever goes into a URL.

### Changed

- **Faster shelf and Insights.** Scrolling a large shelf no longer stutters
  (janky frames down from about 70 to 0–1 in a 4,000-book test), and changing
  the Insights range or stepping through months no longer freezes for a
  moment. The physical room pans and zooms more smoothly too.
- In a scrolled EPUB the arrow keys move a few lines and Page Up/Down a
  screen.

### Fixed

- Large system text no longer cuts off the shelf chips or overflows the book
  page's resume and rating rows.
- The home-screen widget drops a book once it is marked Finished, and the
  widget picker shows a preview instead of a grey box.

### Maintenance

- A repeatable profiling run (`app/tool/perf_run.sh`) to check performance
  before a release; see `docs/PERFORMANCE.md`.

---

## v1.3.5 — 2026-11-13

Your year in a picture, your library in numbers, and reminders for lent books.

### Added

- **Year in review.** Books finished, pages, time, longest streak, best month,
  top authors and genres, and how it compares with the year before — with a
  picture you can save or share. Open it from Reading insights.
- **Library statistics.** Your collection by genre, publication year, format
  and author, the unread pile, and books added per month. In the menu, under
  Reading insights.
- **Loan reminders.** Turn on *Remind me when lent books are due* and your
  phone notifies you the day before and on the due date. Android only for now.
- **Server: scheduled backups.** Set `VELLUM_BACKUP_DIR` (and optionally
  `VELLUM_BACKUP_INTERVAL` in hours and `VELLUM_BACKUP_KEEP`) and the server
  writes a backup on schedule and keeps the newest few. Shown on the console's
  Server page.
- **Server: app passwords.** Make a separate password for each e-reader in the
  console (*People and sharing → App passwords*). It opens only the OPDS
  catalogue, covers and downloads, and can be revoked on its own, so your
  account password never goes into a Kindle or KOReader.

### Fixed

- Tapping the home-screen widget opens the book, not just the shelf.
- The console's *Search inside books* no longer fails to show its separator.
- The sync details dialog is fully translatable.
- A custom reading goal shows the value that was actually saved.

### Maintenance

- Server: `quinn-udp` 0.5.16 for RUSTSEC-2026-0538.

---

## v1.3.4 — 2026-11-13

A newer PDF engine, and the libraries under background sync and Material You.

### Fixed

- **In-book search steps through its matches.** *Next* now moves the counter
  (2 of 33, 3 of 33…); before, it stayed on the first match.
- **A selection dragged backwards across several PDF pages** now selects what
  you dragged over.

### Changed

- The PDF reader uses less memory while scrolling a long book at fit zoom
  (about 70 MB less on a 504-page PDF). Opening, highlights, zoom and
  sharpness measure the same as before.

### Maintenance

- App: `pdfrx` 2.12 (PDFium 0.4.2), `workmanager` 0.10 (Android 16 fixes for
  background sync; checked on an Android 14 emulator, including an update in
  place), `dynamic_color` 1.9 (fills the surface colour roles Material You
  schemes were missing), `qr` 4.0.1, `xml` 7.1.

---

## v1.3.3 — 2026-11-13

A highlighted page stays sharp, and a round of dependency updates.

### Fixed

- **A page with a highlight or note on it no longer goes soft when zoomed
  in.** Highlights were drawn with a multiply blend, and the renderer Flutter
  uses on Linux softens the page underneath while it composites one — more
  the further you zoom. They are now drawn with a blend that gives the same
  colours and leaves the page sharp. Measured at three zoom levels, in day
  and night mode, scrolled and paged.

### Maintenance

- Server: `argon2` 0.6. Passwords stored by earlier versions still verify —
  a test holds one made by the old version — and new ones use the same
  strength as before.
- App: `drift` 2.35 (the database code is regenerated; no schema change),
  `desktop_drop` 0.8, `home_widget` 0.10, `google_mlkit` 0.15, and patch
  updates to `image`, `intl`, `shared_preferences`, `image_picker`, `crypto`,
  `pool`, `flutter_local_notifications` and `flutter_widget_from_html_core`.
- CI: `actions/setup-java` 6 and `osv-scanner` 2.7.

---

## v1.3.2 — 2026-11-12

A month at a time, and Reading insights you can poke at.

### Added

- **Month by month.** Reading insights opens a page per calendar month: pages,
  time, days read, the average for a reading day, your longest sitting and
  best day, a calendar of the month, the books you finished, and — if you set
  a daily goal — how many days met it. It says how the month compares with
  the one before in a plain sentence, measuring an unfinished month against
  the same days of the previous one. Arrows and a list step back through
  earlier months.
- **A range for Reading insights**: Last 30 days, This year or All time, next
  to *Default*, which is the page as it has always been. Streaks, the 12-week
  map and goals keep their own windows, and the page says so.
- **Days you can tap.** A square on either heat map opens that day's pages,
  time and books. The grid takes arrow keys and reads out day by day to a
  screen reader.

### Changed

- The 12-week heat map is taller: its squares grew so a finger can hit one.

### Maintenance

- Server: patch and minor updates to serde_json, uuid, sha2, tokio-util,
  rcgen, flate2 and libc.

---

## v1.3.1 — 2026-11-12

Reading goals, and what a single book has cost you in hours.

### Added

- **Reading goals.** Reading insights opens on a Goals card with two optional
  targets: books finished this year and minutes read a day. The year goal says
  where you stand against an even pace — on pace, ahead or behind, never a
  telling-off — and the daily one shows today and how many of the last seven
  days met it. Both are off until you set one, and kept on this device.
- **Your reading, per book.** A book you have opened shows the time spent on
  it, the number of sittings and the first and last day, on its own page. For
  a PDF it adds your pace on that book and an estimate of the time left; an
  EPUB records chapters rather than pages, so it shows time and sittings and
  does not invent a pace.

---

## v1.2.3 — 2026-11-12

The whole app can be translated, and the server's console has been rebuilt
around a sidebar.

### Added

- **The app is translatable.** Every screen, dialog and notification now reads
  its text from `app/lib/l10n/app_en.arb` — about 1,600 messages, with real
  plurals — and `docs/TRANSLATING.md` explains how to add a language. Status-bar
  notifications follow the phone's language too. Vellum still ships in English
  only; this is what lets that change.
- **Console: an Overview page.** Counts, loans that are overdue or due this
  week, borrow requests waiting on you, unread notifications and recent
  activity. A member sees only what their account may.
- **Console: a Server page** for the owner — the running version and its
  features, storage, a backup download, a check for orphaned files (which
  reports first and deletes only after a separate confirmation), and the
  configuration in effect, read-only and without secrets.

### Changed

- **The console has a sidebar** in four groups — Library, Lending, People and
  sharing, Server — and every page has its own address, so reload, Back and
  bookmarks work. On a phone it folds behind a Menu button. Statistics, the
  activity log and rooms are pages rather than dialogs; Statistics now lives on
  the Server page, and its old address still works.
- Members no longer see owner-only pages in the console's menu. (The server
  refused them before as well; they are simply not offered now.)
- A handful of messages read correctly for one item: "1 shelf", "1 book was
  skipped".

### Internal

- The console's single 3,100-line script is 35 modules, still compiled into the
  server binary with no build step.
- CI and release builds are pinned to Flutter 3.47.9. Flutter 3.50 deprecates
  `package:flutter/material.dart`; moving to it is planned work.

---

## v1.2.2 — 2026-11-11

The server can be pulled instead of built.

### Added

- **A published server image.** Every release now pushes the server to Docker
  Hub and to GitHub's registry (`ghcr.io/andreivladescu/vellum-server`), for
  `linux/amd64` and `linux/arm64` — so a Raspberry Pi pulls the same tags —
  as `X.Y.Z`, `X.Y` and `latest`.
- **Translatable text, part two.** The readers, Preferences, Reading insights
  and the trash read their strings from the same file as the shelf.

### Changed

- **`docker compose up` pulls the image** rather than compiling the server.
  Pin a release with `VELLUM_VERSION=1.2.2`; `docker-compose.build.yml` builds
  from source instead. `docs/DEPLOYMENT.md` covers pulling, pinning and
  upgrading.
- Counts in the readers and Preferences are proper plurals now, so "1 sample
  books" and its relatives are gone.

---

## v1.2.1 — 2026-11-11

The reader opens a book the first time you ask, a new install has something on
the shelf, and your ratings follow you between devices.

### Fixed

- **A PDF opens on the first try.** The first book opened after starting the
  app could sit on "Opening…" until you went back and tried again. The viewer
  was being handed a new document reference on every rebuild while the PDF
  engine was still starting up; it now keeps one, and the engine starts with
  the app.
- **A highlight or note is still there when you reopen the book.** A page's
  text was being read before the page had loaded, which came back empty and
  was remembered for the rest of the session.
- **Ctrl+F puts the caret in the search box**, even after you have clicked on
  the page, and pressing it again selects the old query.
- **The search box is readable in every reader theme.** Its text, hint and
  caret take the page's own foreground colour instead of the app theme's.
- **Arrow keys work while typing a search.** The reader was taking them for
  page turns.
- **"Ask a model about this page" works straight after opening a book**
  instead of reporting that the page may be a scan.
- **A book nudged out of an overlap stays on its shelf**: it tries the other
  side before sliding past the shelf's end.
- A page going soft after *Note on selection* has two mitigations in — the
  pages no longer repaint for animations outside them, and saving a note
  repaints less — but the cause is not confirmed. Reports welcome.

### Added

- **Sample books.** *Try it with a few sample books* on the first-run sheet
  and the empty shelf adds four public-domain books from Standard Ebooks to a
  "Samples" shelf. They stay on this device, never reach a server, and are
  removed from Preferences in one tap.
- **Search as you type in PDFs**, with Enter for the next match and
  Shift+Enter for the previous one.
- **Copy diagnostics** in Preferences: versions, platform, counts and the last
  few errors on the clipboard for a bug report — no titles, authors, file
  names, server address or account details. Errors are kept in memory only.
- **Translatable text, part one.** The shelf, first-run, add-book and book
  pages read their strings from one file; `docs/TRANSLATING.md` says how to
  add a language. The readers and Preferences follow.

### Sync

- **Your rating syncs**, per person, alongside your reading status. It has its
  own clock, so a device that missed a "finished" can neither clear a rating
  nor un-finish the book. Needs server migration 0038; an older server simply
  keeps receiving statuses without ratings.
- **Opening a book no longer overwrites "finished" from another device.** The
  automatic "reading" is recorded as a guess, and a guess never replaces a
  status you chose.
- A reading history brought in by an import is now uploaded.

### Security

- Server: `zip` 9, and patch releases of rustls, rustls-webpki, webpki-roots,
  tokio, quinn-proto, rustix and ctutils, for sixteen advisories. The server
  never extracts archives, so the `zip` ones were not reachable.
- RUSTSEC-2026-0459 (bundled SQLite) is knowingly ignored until a `sqlx`
  release accepts the fixed `libsqlite3-sys`; the server only ever opens its
  own database.

---

## v1.1.11 — 2026-10-08

A speed release: a big library opens, scrolls and syncs much faster, and the
heavy jobs — hashing an import, verifying a backup — no longer freeze the
screen while they run.

### Changed

- **A large shelf opens in a fraction of the time.** The library database now
  indexes the columns books are looked up by: at 5,000 books the shelf query
  went from 396 ms to 18 ms.
- **Keeping your place costs next to nothing.** The library is opened in
  SQLite's write-ahead-log mode, so the write behind every page turn dropped
  from about 12 ms to 0.15 ms.
- **Shelf covers come from thumbnails** sized for the shelf and made in the
  background, instead of decoding every full-size image: 92 covers decode in
  201 ms rather than 755 ms and read 4.7 MB from disk rather than 25 MB. A
  cover you replace is never shown stale.
- **Importing hashes files in the background, several at once.** A 1.1 GB
  import that held the screen for 10.4 s now takes 4.0 s and leaves it free.
  Attaching a file, making a backup and the EPUB search indexer moved off it
  too.
- **Verifying a backup no longer freezes the app.** Decrypting, unzipping and
  checking a 300 MB archive used to lock the screen for 2.65 s; the worst
  hitch now is 46 ms.
- **Long EPUB chapters stay smooth.** The night-mode and highlight rewrite of
  a chapter runs once per change instead of on every redraw — for an 8 MB
  chapter, 175 ms down to 0.05 ms.

### Sync

- **Editing a book no longer re-uploads its cover.** The server now names a
  cover by a hash of its bytes, so the app skips sending one the server
  already has, and an identical re-upload is a no-op. Changing a title moves
  no cover bytes at all.
- **A push asks only about the books it carries.** Every push used to fetch
  the whole library's file list — 4.4 MB at 5,000 books — to avoid
  re-uploading files. A small push now asks about its own books' files, and
  books without files ask nothing.
- **A pull sends its requests together** rather than one after another: a
  pull with nothing new, at 50 ms of latency, went from 862 ms to 136 ms.
- **The server gzips JSON responses** over 1 KB: a 5,000-book listing goes
  from 4.38 MB to 273 KB on the wire.

Mixed versions work. A v1.1.11 app syncs with an older server, which simply
keeps receiving covers on every push, and an older app syncs with a v1.1.11
server.

### Security

- Server: rustls updated to 0.23.45 for RUSTSEC-2026-0285.

### Fixed

- **The Android app builds on a fresh machine again.** Gradle was pinned to
  one specific JetBrains JDK download that foojay has since withdrawn, so
  every machine without it cached failed with `400 Bad Request`. It now runs
  on any JDK 21.

---

## v1.1.10 — 2026-09-20

A fresher reading-insights screen, and three small reader and console
glitches gone.

### Added

- **The reading insights screen has more to say.** Lifetime totals (pages
  read, time spent, books finished, this week against last week), a best-day
  callout, a new "when you read" chart of which hours you actually reach for
  a book, a "where you read" breakdown once more than one device has logged a
  sitting, and an "on paper or on screen" format split alongside the existing
  genre one.

### Fixed

- **Pinch-zooming a paged PDF no longer jumps or recentres itself.** The page
  was being snapped back to its resting position in the middle of the
  gesture, fighting the fingers doing the zooming.
- **A slow self-scroll no longer pauses itself**, especially on a phone: at
  very low speeds a frame can legitimately move less than a pixel, and the
  stuck-detector was mistaking that for actually being stuck.
- **The console's invite-link dialog no longer flashes shut** right after you
  add a person — the People list was refreshing itself out from under the
  dialog the instant it opened.

---

## v1.1.9 — 2026-08-26

Opening either file of a book that has two, reminding a borrower a book is
due, and three things about how the page moves under your finger.

**Upgrade the server too** for the loan reminders: the switch, the wording and
the per-loan opt-out all need migration 0037. The app is ready for it either
way — a 1.1.9 app against an older server simply has a switch nothing acts on.

### Added

- **A book with a PDF *and* an EPUB can open either.** Before this the PDF
  always won and the EPUB could not be reached at all. The Read button becomes
  a menu, each file listed with its own place in it — "PDF · page 214 (38%)",
  "EPUB · not started" — because page 214 of one edition is not page 214 of a
  translation.
- **And it offers to carry your place across.** Opening a file you have not
  started, when another is halfway through, asks whether to go to the same
  fraction of this one — in either direction, PDF to EPUB or back. Offered and
  never applied, and it says plainly that the same fraction of a different file
  may not be the same passage.
- **A borrower can be emailed when a book is due.** One a few days before, one
  on the day, one when it goes late, and then silence — each sent once, so a
  restart cannot repeat them. Off until you switch it on in the console, where
  the lead time and all three messages live; the messages are templates, so
  `{title}`, `{borrower}`, `{due_date}`, `{loaned_date}`, `{days}` and
  `{library}` are yours to arrange. A single loan can opt out when you lend it
  — a book handed across the kitchen table needs no email — and a server with
  no mail configured says so rather than offering a switch that does nothing.

### Fixed

- **Swiping to turn a page no longer shifts it first.** In page-by-page mode at
  its resting zoom the page is already shown as it is meant to be seen, so a
  drag had nothing to reveal and the little lurch before the turn read as a
  glitch. Zooming is untouched, and a page you have zoomed into still pans.
- **Panning sideways stops where the paper does.** Zoomed in, you could go on
  dragging long after the page had run out, leaving background on both sides —
  pdfrx's own limit is the *document*, which is laid out with margins, not the
  page.
- **The self-scroller goes down to a page every five minutes**, and its steps
  at the slow end are a tenth rather than a quarter: dense text needs somewhere
  to sit down there, not a cliff onto the floor.

---

## v1.1.8 — 2026-08-24

Picking up what you wrote, looking a wanted book up by its ISBN, and the
sync error that turned up after an afternoon with the pen.

**One limit worth knowing.** Writing syncs a page at a time: a page's marks are
one thing, so if two devices both draw on *the same page* between syncs, the
later one replaces the other's marks rather than merging them. Different pages,
and different books, are unaffected.

### Added

- **What you wrote can be picked up again.** A select tool: tap a stroke or a
  note to choose it, drag it where it should have gone, and drag a note's
  corner to turn it and change its size in one motion — with buttons for the
  same, since a corner handle is nine pixels wide and a mouse deserves better.
  A selected note can be re-typed or deleted.
- **Look a wishlist book up by its ISBN** — ten digits or thirteen, since a
  barcode and a copyright page say the same thing two ways. There's a field
  when you add one, and *Look up online…* in an entry's own menu.
- **A book with no PDF gets a cover anyway.** There's no first page to take one
  from, so the catalogues are asked instead: automatically for a new wishlist
  entry, and from any book's edit sheet. Only the blanks are filled — what you
  typed is what you meant — and a title search has to actually match, so your
  copy of Dune doesn't quietly end up wearing the cover of the Dune
  Encyclopedia.

### Fixed

- **"An annotation deletion could not be sent: no such annotation"**, on every
  sync, after an afternoon with the pen. A page drawn on and rubbed out between
  two syncs leaves a tombstone for something the server never saw — which is
  the state the tombstone wanted anyway. The check for that read the error's
  text instead of its status code, so it never matched.
- **The reader's toolbar drew over the back arrow** on a phone. An `AppBar`
  gives its buttons their intrinsic width and squeezes the *title*, so a row
  that is too long doesn't complain — it overlaps. The bar has a width budget
  now, and what doesn't fit folds into the overflow menu **by name**, so
  nothing becomes unreachable.
- **A note in the margin can be resized again**: its corner handle sits off the
  paper, and an off-page touch used to be ignored outright. A drag also keeps
  the view it started in, so pinching part-way through moves the page without
  dragging the mark out from under your finger.

---

## v1.1.7 — 2026-08-24

Writing on the page, a scanner that finds more books, and the bugs a hunt
through all of it turned up.

**Upgrade the server too** if you want your writing on your other devices: it
rides the same per-account channel your highlights do, and needs migration
0036. Until then the app keeps it locally and waits — it does not fail the
sync.

### Added

- **Write on a PDF page** — a pen, an eraser and a text tool. Marks are stored
  in the page's own coordinates, so a line stays on the same word at every zoom
  and on every device, and they are **yours**: they ride the same per-account
  channel your highlights do, so a library you share carries your marks and
  everyone else's separately and none of you sees the others'. Not in the EPUB
  reader — reflowable text has no fixed page to anchor a stroke to.
- **A barcode is now asked about six ways.** A book that "isn't in the
  database" is usually in one of them under another key: Open Library's search
  index, Google Books and Open Library's *edition* records are each asked, and
  then all three again under the ISBN-10 form of the same barcode — records
  made before 2007 are keyed by it and plenty were never re-indexed. A book
  that is found still costs one request.

### Changed

- **The scanner's viewfinder gets the whole screen.** The camera used to take
  the top three-fifths, and the scanner centres its box inside its own preview
  — so the box sat a third of the way down, nowhere near where the phone is
  pointed. The controls float over the bottom of the picture instead.

### Fixed

- **Writing would have failed every sync against an older server.** A kind the
  server does not know is a 400 — an error rather than "no such endpoint" — so
  the push would have reported a failed sync on every pass and never let go.
  The app asks the server what it can take, and holds the writing back until
  the answer is yes. Highlights and notes go regardless.
- **The eraser could bring a stroke back.** It rubbed out a copy of the page
  taken when your finger went down, so anything that arrived from another
  device mid-drag reappeared when you lifted it. It replays the eraser's path
  over the page as it stands.
- **A hung catalogue no longer stalls a scan** — each source gets eight seconds
  to answer.
- **The scanner's ISBN field sat under the keyboard** on a short screen.
- **The About box said 0.1.0**, and had done for eleven releases: the number
  lived in the source instead of coming from the build. It reads the installed
  version now, so it cannot drift again.
- **A burst of edits stamped a row seconds into the future** — adding five
  books to a shelf is five edits in one second — and until real time caught up
  the device ignored changes arriving from elsewhere as older than what it
  held. Capped at one second.
- A page of writing exports as a line saying so, rather than an empty heading.

---

## v1.1.6 — 2026-08-22

The sync bugs behind "only the new notes made on a book sync" and "the book I
finished is still unread on the phone", and a few things the reader wanted
after a week of use.

**Upgrade the server too.** The two sync fixes are a server change and an app
change working together; the app alone fixes nothing until the server has run
migration 0034.

### Fixed (a sync bug hunt)

- **An edit the server silently threw away.** It stamps a row's `updated_at`
  with its own clock, then refuses any push whose timestamp isn't newer than
  that stamp — answering 200 while doing it, so the app couldn't tell. Two
  everyday edits landed in that hole: changing only a book's **authors or
  genres**, which marked the row for sending without moving its clock (so it
  was rejected every single time, on every device), and any edit made on a
  device whose clock runs behind the server's. Both were then quietly replaced
  on the next pull, since the server's copy looked newer. An edit is now
  stamped later than the row it edits, not merely "now".
- **A sitting synced mid-read was frozen half-finished.** A sync while a book
  was open published "ended 09:10, page 24" of a sitting that ran to 10:05, and
  the server kept the first version of a session and ignored the rest — so
  every other device held a truncated sitting, and the reading pace measured
  from it was wrong. Sittings are published when they end, and the server now
  accepts the correction for the ones already stored.
- **A photo of a shelf could be invisible to your other devices** — the same
  clock confusion the notes and positions had, in the one channel migration
  0034 missed.

### Fixed

- **A note written on one device could never reach another.** Every personal
  row — highlights, notes, sittings, reading positions — carried one timestamp
  doing two jobs: the writing device's clock, which is what decides
  last-write-wins, and the filter for "what changed since my last sync", which
  has to be the server's. So a note written on Monday and pushed on Friday was
  invisible to a device that had synced on Wednesday: it arrived after that
  device's cursor and was stamped before it, and no later sync would ever
  reconsider it. The two clocks are now two columns. The upgrade also stamps
  every existing row as changed, so each device receives its own personal data
  once and the gaps close.
- **Reading status never synced at all.** "Finished", "Wishlist" and the dates
  behind them had no server representation, so a book you wanted on the phone
  arrived on the tablet as one you own, and a book read to the end stayed
  unread everywhere else. It now travels on the per-user channel — like your
  private notes, and for the same reason: in a shared library "I finished it"
  is a fact about the reader, not about the book, and it stays off the book row
  that everyone can see.
- **A page turn on one device didn't show on the other.** The same
  clock confusion as the notes above: a position pushed after another device
  had synced was filtered out by its own timestamp.

### Added

- **Selecting text leaves reading mode.** Highlight, note, look up and
  translate all live in the toolbar that reading mode hides, so asking for one
  of them now brings the toolbar back.
- **A quiet line in the corner while the chrome is hidden**: where you are, how
  far through, and — when your pace has been measured — how long is left.
  Reading mode only; with the toolbar up, the counter already says it.
- **Books you have finished are marked on the shelf**, with a small blue check
  on the spine — inside the spine's own bounds, so it never sits on the book
  beside it.

---

## v1.1.5 — 2026-08-21

Sixteen notes from a week of using the app, and their answers. Most of them
land in the reader: it can hide itself, turn pages from a swipe, scroll at
your own pace, look a word up without a network, and hand a passage to a
model you choose. The rest are the small things that made the app feel wrong
— a fit that didn't fit, a sync that refused the first press, a library that
couldn't scroll in landscape.

### Added

- **Reading mode**, in both readers: the toolbar goes, the scroll thumb goes
  with it, and the screen is held awake — reading is the one thing you do
  with a phone without touching it, and a page that dims halfway down is why
  people tap at nothing. A swipe down from the top edge brings the chrome
  back, the way a video player does; a strip nothing else uses, because taps
  are how pages turn.
- **The page turns from a swipe** in page-by-page mode — up and left forward,
  down and right back, so nobody has to remember which one this reader
  wanted. Only while the page is at its resting zoom: once you have zoomed
  in, dragging is how you look around the page.
- **A vertical drag stays vertical** in continuous mode when you are zoomed
  in, so reading down a column no longer drifts sideways off the text.
- **The page can scroll by itself.** Press play and it moves continuously at
  a speed that starts from your own recorded sittings — pages a minute in a
  PDF, lines a minute in an EPUB, since an EPUB has no pages and a line is a
  thing the settings know the exact height of. A floating slower/faster
  control stays visible in reading mode, a finger on the page holds it still
  and it carries on when you lift, and in an EPUB it rolls into the next
  chapter instead of stopping at the break. With no measured pace it starts
  from a slow default rather than inventing one.
- **Look a word up without leaving the book.** Select a single word and the
  reader offers definitions, synonyms and WordNet's own examples. The
  dictionary is an 11 MB download, offered where it is first wanted and
  removable from the reader's options; every lookup happens on the device, so
  no word you read is ever sent anywhere. Words only, not phrases — the
  button appears for one and not the other, rather than appearing always and
  returning nothing.
- **Ask a model about a passage, a page or a chapter.** One OpenAI-compatible
  request, so a model you run yourself (Ollama, LM Studio, llama.cpp, vLLM)
  and a paid service are the same code path with a different address in it.
  Nothing is configured by default and nothing is sent until you name a
  server: the sheet shows the text before it goes and names the host it goes
  to. An answer can be kept as a note on the passage.
- **The page counter says what you want it to say.** Hold it — or right-click
  — to cycle through page and total, percent, pages read, pages left and time
  left; the reader's options offer the same list. Time left is measured from
  your own sittings, and shows a percentage rather than inventing a pace when
  there is nothing to measure yet.
- **Android shows the sync notification by default**, for background syncs
  and for the one at launch, not only for a sync you asked for by hand.

### Fixed

- **Fit width didn't fit the width.** Fit page worked because it zooms *out*;
  pdfrx's page fit refuses to zoom in, so asking for the width did nothing at
  all. It now goes to the page's own width directly.
- **"A sync is already in progress" on the first press, working on the
  second.** The sync at launch is silent by design, so the Sync button — which
  watched only its own state — looked idle while one was running. It now
  watches the service, says *Syncing…* and stays disabled until it is free.
- **Disconnect did nothing on Android.** It said goodbye to the server before
  changing anything locally, so against a server that had gone away it hung
  on the network and never disconnected. It now clears the session first and
  says goodbye afterwards.
- **The library couldn't be scrolled in landscape.** The recently-read strip
  took about 200px of a 280px-tall body, leaving the shelf no room; below a
  short screen it now shows one compact row and gives the rest back.
- **A book's page listed every annotation in a fixed-height box** that fought
  the page's own scroll. It shows three, with the rest behind a button that
  opens the full panel.
- **Continuous mode could be dragged off into empty space** — the axis lock
  replaced pdfrx's own boundary clamp instead of adding to it, so nothing
  held the document inside the view.

---

## v1.1.4 — 2026-08-19

Physical copies get their own overlay in the app and the console, Android
sync gets a status-bar notification and survives being backgrounded, and a
round of console fixes: two caching bugs that made earlier fixes look like
they hadn't shipped, a real one behind the "still looks cramped" report, and
the room viewer no longer needing a second sign-in in its own tab.

### Added

- **Physical copies now open in an overlay** instead of spending a full row
  per copy on the book page — a book with three or four copies used to be
  mostly copy rows. A single summary button ("3 physical copies") opens a
  sheet with the same detail as cards: location, lending state, condition
  photos, past borrowers, lend/return — plus a **delete button** per copy,
  confirmed, that warns specifically when the copy is on loan. The
  console's book table gets the same thing: a **Copies** button per row
  opens a modal with the same list and per-copy delete.
- **The login throttle is configurable** — `VELLUM_LOGIN_MAX_FAILURES`
  (default 10, matching the previous hardcoded limit) sets failed logins
  per email/IP per 15 minutes before throttling kicks in; `0` disables it.
  Has to be set before the server starts: someone locked out by it has no
  session to reach a console setting with.
- **An owner can rename anyone** in People, not just themselves — the one
  field an invite typo used to stick you with forever, since only the
  invited person could previously fix their own display name.
- **Android sync shows a status-bar notification with a progress bar** for
  as long as it runs, and now survives the app being backgrounded instead
  of the sync dying mid-request with a DNS lookup failure.

### Fixed

- **A failed login no longer claims your session expired.** A wrong
  password (or a throttled account) showed "Session expired — please log
  in again", which sent at least one person chasing the wrong problem; it
  now shows the server's real reason.
- **Opening a room or the reader from the console worked only if you
  happened to still be signed in in that exact tab.** Both open in a new
  tab, and the session doesn't carry over to a tab a new window opens —
  so both always failed with "sign in to the console first", even signed
  in one tab over. The console now hands the session across in the URL it
  opens with.
- **Two caching bugs made server-side fixes look like they hadn't
  shipped.** The room viewer and reader pages never got the cache header
  `console.js`/`console.css` already had, so a browser could keep serving
  a pre-fix copy after an upgrade; separately, a CDN in front of the
  server (Cloudflare, reported in the wild) could do the same regardless
  of that header, since `no-cache` still permits storing a response if
  the cache never actually revalidates it. Every embedded console page
  now sends `no-store`, which forbids storing the response at all.
- **Form fields in the console's dialogs didn't reliably stack under
  their labels.** The base `.row` layout class was missing `display:flex`
  entirely, so every inline `gap`/`align-items`/wrap style built on top of
  it — across roughly 40 places — was doing nothing; it went unnoticed
  because unwrapped content just falls back to normal inline flow and
  looks close enough. Exposed by the invite form needing a real wrap on a
  narrow window, and by extension the near-identical "Grant access" row
  on the Sharing page, which had the same problem on all three of its
  fields.
- **The OPDS browser's intro screen could hide its own last catalogue
  card** behind Android's gesture bar — the same missing-inset bug class
  fixed for seven other pages in v1.1.3, on an eighth it missed.

---

## v1.1.3 — 2026-08-16

A round of Android polish, a safer sqlx upgrade, and console/invite fixes.

### Added

- **Invite someone as an owner** — a third level beside view-only and
  read-and-write. An owner invite grants no share and stores no scope,
  matching what "owner" already means everywhere else; the People screen
  says which of the three a pending invite is for.
- The console's People screen shows whether **email is configured** and who
  it sends as, a **Send me a test** button that reports the mail server's
  own refusal back to you verbatim, and a **Set up email** panel listing the
  variables to set when it isn't.

### Changed

- **Invites ask for a name and an email as two separate fields.** Typing a
  username into the address box — what people were actually doing — is now
  corrected rather than rejected as an invalid email. The name follows the
  invite to the join screen as a default, so leaving it blank there still
  arrives as a person rather than an email address.
- **The invite link is always handed back** in the console, even after it's
  been emailed, so a link that lands in someone's spam folder can still be
  recovered without withdrawing and re-minting the invite.
- Every confirm/prompt dialog in the console is a real modal now, not the
  browser's.
- **Granting the same person the same access twice now updates the existing
  grant** instead of creating a silent duplicate — revoking used to leave a
  phantom copy of the access behind, which read as a revoke that did nothing.
- Docker Compose: SMTP variables are actually passed through to the
  container now (they previously only substituted into `.env` and never
  arrived), and a `DOMAIN` guard that misfired on correctly configured
  setups is gone.
- Server dependencies updated, including **sqlx to 0.9** — its new
  compile-time guard against dynamic SQL strings meant auditing every
  non-literal query in the server by hand; each one checked out (fixed
  column lists and closed sort keys, never raw input — real values still go
  through bind parameters).

### Fixed

- **Android's room editor had a crowded, half-broken toolbar.** Its search
  field used to be squeezed behind seven always-visible icons; search now
  takes over the bar the way in-book search already did, and the
  less-used actions (add a prop, room contents, zoom) moved into **More**.
- **The app goes properly fullscreen on Android now.** The status and
  navigation bars are hidden and only reappear on a swipe from the edge,
  instead of always sitting drawn over the content — which is what put the
  gesture bar over the Physical tab's toolbar and its *Add books* button.
- **Seven lists could hide their own last row** behind Android's gesture
  bar: trash, an author's books, series, the wishlist, duplicate books,
  search results and scanned books all lacked the bottom padding the
  *Move to trash* button already got, so the last row's action — Restore,
  Undo, a merge — could be unreachable.
- **A book's sharing actions no longer crowd the toolbar.** Ask to borrow,
  ask to edit and send to a device now collapse into one **More** button
  instead of stacking up to eight icons at once on a shared, connected book.
- A rare 500 on deleting a book under load, caused by a stale-snapshot
  transaction race on a loaded server — writes now take their lock up front
  rather than upgrading a read partway through.
- The console no longer signs you out the instant any request gets a 401;
  it double-checks with the server first, so one refused request doesn't
  cost you your place mid-task.

---

## v1.1.2 — 2026-08-12

Small bug & UI fixes

### Fixed

- Release automation and CI hardening updates from
  [#11](https://github.com/AndreiVladescu/Vellum/pull/11).

---

## v1.1.1 — 2026-08-06

A small release: one new way to look at your library, and the release
machinery made harder to get wrong.

**If you are upgrading on Linux, read the last section first.** The
application id changed, and on Linux that is where the app keeps its files.

### Added

- **A list view.** A third choice beside spine-out and cover-out, in
  *Preferences → Books on the shelf*: one line per book and no artwork, so a
  screenful is dozens of books rather than a dozen. It shows the things a spine
  cannot — the author, whether there is a file to open at all, how far into a
  book you are, your rating and its status. The *B* shortcut now cycles all
  three views instead of flipping between two.

### Changed

- **Your whole library is in one directory now.** The catalogue used to sit in
  your Documents folder while the covers, book files and settings it describes
  lived under the application-support directory — so backing Vellum up by hand
  meant knowing about two places. The database moves in beside them on first
  start, with its write-ahead log, and copying that one folder now copies
  everything. An existing database at the destination is never overwritten, and
  a move that cannot complete leaves the original where it is.
- **Docker Compose no longer insists on Caddy.** `docker compose up -d` now
  starts the server alone on `127.0.0.1:3000`, for anyone who already runs
  nginx, HAProxy or Traefik — `packaging/nginx.conf.example` is a working server
  block. `docker compose --profile caddy up -d` keeps the automatic-TLS setup.
  `VELLUM_PUBLIC_URL` can be set directly for a proxy that is not simply
  `https://<domain>`.
- **The application id is now `app.vellum.Vellum`**, replacing
  `com.avladescu.vellum` — a name that belongs to the project rather than to a
  person. See below for what that means if you already have Vellum installed.
- Store metadata for F-Droid and other listings lives in `fastlane/`, and
  [docs/FDROID.md](docs/FDROID.md) is honest about what currently stops
  f-droid.org building Vellum: PDFium arrives as a prebuilt binary, and ML Kit
  is proprietary.

### Fixed

- **A tagged release can no longer ship debug-signed Android artefacts.** v1.1.0
  did, because a missing signing key only produced a warning in a build log. A
  release without signing secrets now simply has **no Android artefacts** — the
  rest still ships — and the check reads the built APK rather than trusting that
  a key was configured, since a wrong alias falls back to the debug key just as
  silently. A debug-signed install can never be upgraded in place, so publishing
  one is worse than publishing none.
- **Each platform's checksums have their own name.** All four build jobs wrote a
  file called `SHA256SUMS`, and release assets must be uniquely named, so three
  of the four were dropped. They are now `SHA256SUMS-linux`, `-windows`,
  `-macos` and `-android`. (GitHub also shows a SHA-256 for every asset itself,
  so nothing was ever unverifiable.)
- The server's systemd unit points its `Documentation=` at the real repository.

### Upgrading

**Linux.** Two things move in this release, and only one of them moves itself.

The **database** relocates on its own, out of `~/Documents/vellum.sqlite` and
into the application-support directory. Nothing to do.

Your **covers, book files and settings** do not, because the directory holding
them is named after the application id — which changed. A fresh v1.1.1 looks in
`~/.local/share/app.vellum.Vellum` while they sit in
`~/.local/share/com.avladescu.vellum`, so the symptom is a library that still
lists every book but has lost their covers, their files and your settings. Move
the directory **before first launch**:

```sh
mv ~/.local/share/com.avladescu.vellum ~/.local/share/app.vellum.Vellum
```

If you have already started v1.1.1 once, it will have created the new directory
and moved the database into it. Close Vellum and copy the rest in on top —
there is no `vellum.sqlite` in the old directory to clash with, because before
this release the database was never kept there:

```sh
cp -r ~/.local/share/com.avladescu.vellum/. ~/.local/share/app.vellum.Vellum/
```

**Android.** The id *is* the package name, so v1.1.1 installs as a separate app
rather than updating v1.1.0. Uninstall the old one once you have moved anything
you want to keep. (v1.1.0's Android builds were debug-signed and could never
have been updated in place regardless — see above.)

**macOS and Windows** store per-application data under the same renamed
identifier; the same "lost its covers and files" symptom applies, and the same
fix — move the old directory to the new name before first launch.

---

## v1.1.0 — 2026-08-05

Everything here is additive: your library, its files and its database carry over
untouched. The app's schema moves 28 → 30 and the server gains two migrations,
both applied on first start.

The theme of this release is **things that used to need a server, and no longer
do** — searching inside your books, and translating a passage — plus a Linux
release that installs like a normal program.

### Reading

- **Translate the passage you have selected.** The Translate button appears
  beside the highlighter when you select text: pick the languages, read the
  translation, and keep it as a note on the passage if it is worth keeping.
  **Nothing is sent anywhere.** On Android and iOS it runs on the device, with
  language packs you download and delete under *Languages*; on a desktop it uses
  a translator installed on the machine (Argos Translate or Apertium) and says
  exactly what to install if there is none. Where both engines are present, the
  one that actually has your language pair answers.
- **Search inside your books, offline.** A local full-text index over book
  *contents*, so the search box finds a phrase that appears in the body of a
  book and not in its catalogue entry. Desktop only and off by default — the
  index is roughly the size of the text it holds, and it should not appear on
  your disk unasked.
- The reader no longer reopens the document when night mode is toggled, which
  used to lose your place.
- A book that will not open now says so, and offers to try again, instead of
  showing a blank page.
- The reader spends far less memory on a phone: the shelf's covers are handed
  back when a book opens, and both the image cache and the page cache are
  bounded.

### Your library

- **A page for your series**, showing what you have and which volumes are
  missing from a run.
- **Tap an author** to see the rest of their books.
- **An overdue book comes and finds you** — the drawer's Loans row carries a
  count of loans wanting attention. Everything else on that screen you go
  looking for; an overdue loan is the one thing that should arrive on its own.
- **Keep a book on this device only.** A cloud button on the book's page stops
  it syncing in either direction, without hiding it from you.
- Imports keep your **ratings, shelves and reviews** — the columns a Goodreads
  or StoryGraph export actually carries.
- The OPDS browser offers somewhere to go rather than an empty address bar.
- *Open in another app* opens the book in another app on Android, instead of
  handing it to the share sheet.
- The health check reports the things only you can decide about.

### Physical books

- A room you published from one device can be **brought down onto another** —
  before this your own rooms were invisible everywhere else.
- A shared room arrives **with its ornaments**, and a prop's artwork is no
  longer its collider, so a book can sit under a plant's leaves.

### Sharing

- **A share link can carry a password.** The URL alone stops being enough,
  which is what a link posted into a group chat needs. Argon2-hashed, throttled
  per link and per address, and a revoked or expired link cannot be unlocked.
- **A link's address can be read again.** It used to exist only in the dialog
  that created it — see *Security* below for the trade that makes this possible.
- **A Shares screen**: every public link in every state (live, expired, used up,
  revoked) and every account share, on one page, with the URL and a Revoke.

### The console

- **The master account can be created from the console.** A fresh server used to
  show a login box with nothing to log in as; it now opens on a *Create the
  master account* form, and asks for the bootstrap token when one is set.
- Shares, People and Borrow requests are **pages** now rather than boxes
  floating over the library.
- *Fetch metadata* looks the book up under the title you just typed, and
  **nothing in the detail panel is written until you press Save** — a wrong
  match costs a Cancel instead of an edit to undo.
- The sign-in and first-run forms were redrawn.

### Linux

- **An AppImage, a `.deb` and an installer.** The AppImage is one file; the
  `.deb` and `install.sh` put the app out of the way and leave a single `vellum`
  command on your PATH.
- The window and launcher **icon now appears** — including on a build you have
  not installed, which is what `flutter run` produces.

### For operators

- `server/.env.example` lists every setting with its default, and
  `docs/DEPLOYMENT.md` gained a section on generating a TLS certificate with
  openssl, including the `subjectAltName` without which every client refuses it.
- The Android release is signed properly **when a keystore is configured** —
  see DEVELOPER.md. Without one it still falls back to a debug key.

### Security

- Share-link passwords are Argon2, never stored or returned in the clear, and
  the unlock rides an HttpOnly cookie rather than a query string.
- **`share_link` now stores its token.** Only the hash was kept before, which
  meant a link's URL existed exactly once and could never be shown again. The
  hash protected the *route* to a book whose row and file sit in the same
  database and data directory, so a reader of that database already had the
  book. Session and password-reset tokens are unaffected and stay hashed.
- `GET /api/auth/registration` reports whether a first account can still be
  made. It answers "open" only in the state anyone can detect by POSTing to
  `/auth/register`, and permanently "closed" once a master exists.

### Known limitations

Carried over from v1.0.0, with one addition:

- **A book sometimes opens blank the first time**, and shows correctly when
  reopened. The cause is not yet found; the reader now shows a spinner and,
  after a few seconds, an explanation with a *Try again* that rebuilds the
  viewer — which is what closing and reopening the book does by hand.
- The code was written by an LLM with a human directing and reviewing it. 1,351
  automated tests run against it (1,054 app, 297 server).
- Desktop builds are unsigned; macOS is Apple Silicon only.

---

## v1.0.0 — 2026-08-02

The first release. Vellum is a personal library manager for digital **and**
physical books that shows your library as a visual bookshelf: you browse your
books spine-out, the way they look on a real shelf, rather than scrolling a grid
of covers.

It runs entirely on your own machine. There is no account to create, and nothing
leaves your computer unless you deliberately set up the optional server.

### Your library

- Add books by searching **Open Library** and **Google Books** — cover, author,
  publisher and description fill themselves in, so you usually type a few words.
- Scan an **ISBN barcode** with a camera, or type the number on a desktop.
- Books with no file are records of physical copies, so a library can be part
  digital and part paper without keeping two systems.
- A **wishlist** for books you want but don't own, off the shelf until you
  attach a file or record a copy — which moves them into the library by itself.
- Every field is editable, and *Revert to library defaults* puts back what was
  originally imported when an edit goes wrong.
- **Reading insights** — sittings, pages turned and books finished.
- Spine colours, lettering, wallpaper, spine-out or cover-out, and light/dark
  are all yours to set.

### Reading

A built-in reader for **PDF and EPUB** that remembers where you stopped, so the
button becomes *Resume reading · 43%* next time.

- Highlights in four marker colours, notes and bookmarks, all listed on the
  book's page afterwards.
- `Ctrl+F` searches inside the book in both formats; `Ctrl+G` jumps to a page.
- Night mode, page colour, and — for EPUBs — typeface, text size, line spacing
  and line width.
- PDFs read either a page at a time or as a continuous scroll.
- Or hand the file to whatever reader you already use.

### Bringing in a library you already have

Imports a **folder of files**, a **Calibre library**, a **CSV or JSON
catalogue** (including Goodreads and StoryGraph exports, which import without
editing), or an **OPDS catalogue**. Each one shows you everything it found and
what it thinks you already have **before writing anything** — nothing is added
until you confirm, and you can untick individual books.

### Physical books

The second tab treats books as objects. Build a room, put bookcases in it, and
record which copy sits where — on a photo of your actual shelves if you want.

- Bookcase templates, shelves, dividers and side panels that books stack
  against.
- Placeable decorations, and wall, floor and lighting for the room itself.
- Add many books to a shelf in one gesture instead of one at a time.
- Shelves are anchored by default and move as a unit, decorations and all.
- **Loans are kept as history**, so returning a book doesn't erase the fact it
  was lent — you keep the record of who had what.

### Optional: a server

You do not need this. The app is complete on its own and works offline. Run one
only if you want the same library on a desktop and a phone, other people with
their own accounts, an OPDS feed for an e-reader, or public links to share a
single book.

- Sync with per-resource control over what leaves the device, and un-publishing
  that takes a resource back off the server.
- Reading position, highlights, notes and reading sittings travel on a
  **per-user channel**, never on the shared book row — a shared library holds
  several people's marks in the same book, and they stay private to whoever made
  them.
- An admin console with an import wizard and a dry run.
- Rooms other people have shared with you.
- Docker and Docker Compose with automatic TLS — see
  [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

### Downloads

| You want | File |
|---|---|
| The app on Linux, no installation | `Vellum-1.0.0-x86_64.AppImage` — `chmod +x` and run |
| The app on Debian/Ubuntu/Mint | `vellum_1.0.0_amd64.deb` — `sudo apt install ./vellum_*.deb` |
| The app on any other Linux | `vellum-linux-x64.tar.gz` — extract, then `./install.sh` |
| The app on Windows | `vellum-windows-x64.zip` |
| The app on macOS (Apple Silicon) | `vellum-macos.zip` |
| The app on Android | the `.apk` matching your phone, usually `arm64-v8a` |
| The optional server | `vellum-server-<your platform>.tar.gz` |

On Linux the `.deb` and the tarball's `install.sh` both put the app out of the
way and leave one `vellum` command on your PATH, plus a menu entry — you never
move `lib/` or `data/` by hand. Reverse either with `sudo apt remove vellum` or
`./install.sh --uninstall`; both leave your library alone. Every archive ships a
`SHA256SUMS` or `.sha256` beside it.

### Requirements

Linux, Windows 10 or later, macOS on Apple Silicon, or Android. The server runs
on Linux (x86-64 and ARM64), Windows and macOS. Building from source needs
Flutter with Dart 3.12.2+ and, for the server, Rust — [DEVELOPER.md](DEVELOPER.md)
has the per-platform guide.

### Known limitations

Worth reading before you point this at a library you care about.

- **The code was written by an LLM.** A human directed and reviewed it, and
  1,245 automated tests run against it (953 app, 292 server), but that is not
  the same as years of use by many people. Keep your book files backed up
  somewhere Vellum isn't the only copy.
- **The desktop builds are unsigned.** macOS wants right-click → Open on first
  launch; Windows SmartScreen wants *More info → Run anyway*.
- **The Android build is signed with a debug key.** It installs and runs, but it
  cannot be published to Play, and it **cannot later be upgraded** to a
  properly-signed build — that would need an uninstall, which loses local data.
  Treat the Android build as a preview.
- **macOS is Apple Silicon only.** No Intel build is produced.
- Metadata lookups contact Open Library and Google Books when you add a book.
  Nothing else leaves your machine unless you configure the server.

### Security

Three rounds of security review are recorded in
[docs/SECURITY_AUDIT.md](docs/SECURITY_AUDIT.md), including the findings that
were fixed and the ones consciously accepted. Dependencies are scanned across
four ecosystems, with Dependabot and osv-scanner in CI.

If you find something exploitable, please report it privately rather than
opening a public issue — see
[CONTRIBUTING.md](CONTRIBUTING.md#security) for where to send it.

### Licence

[AGPL-3.0](LICENSE). You may use, modify and redistribute Vellum, including as a
network service, provided you pass on the same freedoms and publish your source.
