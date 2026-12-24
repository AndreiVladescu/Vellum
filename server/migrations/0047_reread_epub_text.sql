-- EPUB text was indexed with its character codes undecoded (`caf&#233;`), and
-- chapters whose file name is escaped (`Chapter%201.xhtml`) were left out, so
-- neither could be found. Queue every EPUB once more; what is indexed stays
-- searchable until its turn comes.
UPDATE book_text SET status = 'pending'
WHERE file_id IN (SELECT id FROM book_file WHERE format = 'epub');
