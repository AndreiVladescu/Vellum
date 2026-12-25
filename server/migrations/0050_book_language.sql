-- The language a book is in, as an ISO 639 code: 'ro', or three letters where
-- a language has no two ('grc').
--
-- NULL is "nobody has said", and may still be filled in from the book's own
-- file or a catalogue. '' is "somebody took it away on purpose" and stays: it
-- also has to reach the other devices, which a NULL would not. Library data,
-- so it is mirrored by `books.language` in the app.
ALTER TABLE book ADD COLUMN language TEXT;
