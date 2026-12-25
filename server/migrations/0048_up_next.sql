-- "Up next": the books you want to read, in your own order.
--
-- Keyed by user like `book_status` (0034), and for the same reason: in a shared
-- library what *I* read next is not the library's business, and on `book` one
-- person's list would overwrite everybody else's.
--
-- `position` is a sort key, not a number: a short text that sorts between its
-- neighbours' texts byte by byte (the app's `sort_key.dart` makes them). Moving
-- one book therefore writes one row. With 1, 2, 3 a move would renumber the
-- books after it, and two devices reordering offline would overwrite each
-- other's whole list. Two rows may end up with the same key, when both devices
-- put a book in the same place; the book id settles those.
--
-- `removed` carries a removal. The row stays instead of being deleted, so the
-- other devices hear about it, and so a removal and a move of the same book are
-- settled like any two edits: the later one wins, on `updated_at`.
--
-- Two clocks, as in 0034: `updated_at` is the writing device's, for the merge;
-- `synced_at` is this server's, for the delta pull.
CREATE TABLE up_next (
    user_id    TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
    book_id    TEXT NOT NULL REFERENCES book(id) ON DELETE CASCADE,
    position   TEXT NOT NULL,
    removed    INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL,
    synced_at  TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (user_id, book_id)
);
CREATE INDEX idx_up_next_synced ON up_next(user_id, synced_at);
