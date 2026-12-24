-- When a book was put in a tag (`books::changed_since`).
--
-- Sharing changes who can see a book without touching the book, and a delta
-- pull asks for what changed since a cursor. A share already records when it
-- was made; adding a book to a tag that is shared is the same event for the
-- people it is shared with, and nothing recorded it. The book itself must not
-- be stamped instead: its `updated_at` is the last-write-wins clock, and moving
-- it would overwrite edits other devices have not sent yet.
--
-- Server-only, like the tag tables themselves: not in `schema_parity.rs`.
--
-- A constant default with a backfilling UPDATE, never `DEFAULT (expr)`, which
-- SQLite refuses on a table that has rows (tests/migrations_with_data.rs).
-- Backfilled with the time of the upgrade rather than something old, on
-- purpose: the next pull then sends every shared tag's books once more, which
-- reaches the devices that missed them until now. A device that has them keeps
-- its own copy, since nothing about the rows is newer.
ALTER TABLE book_group_item ADD COLUMN added_at TEXT NOT NULL DEFAULT '1970-01-01 00:00:00';
UPDATE book_group_item SET added_at = datetime('now');
