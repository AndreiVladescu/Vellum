-- Smart shelves: a shelf that fills itself from rules.
--
-- `rules` is the app's own JSON (`app/lib/data/smart_rules.dart`), kept
-- verbatim. Null, which is every shelf made so far, is a shelf filled by hand.
--
-- The server never works out which books match: "unread" is a different list
-- for every reader. So a shelf with rules has no `shelf_book` rows, is always
-- `personal`, and goes to nobody but its owner (`shelves.rs`).
ALTER TABLE shelf ADD COLUMN rules TEXT;
