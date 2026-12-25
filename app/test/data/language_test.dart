// A book's language: one code for the many ways it is written, taken from the
// EPUB when nobody has said, and never over somebody's answer.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/language.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/data/metadata.dart';
import 'package:vellum/reader/epub_book.dart';

import '../support/tiny_epub.dart';

void main() {
  group('the code', () {
    test('of every way a source writes it', () {
      for (final MapEntry(key: text, value: code) in {
        'ro': 'ro',
        'RO': 'ro',
        'rum': 'ro',
        'ron': 'ro',
        'ro-RO': 'ro',
        'pt_BR': 'pt',
        'zh-Hant-TW': 'zh',
        ' Română ': 'ro',
        'Romanian; Moldavian': 'ro',
        '/languages/ger': 'de',
        'Deutsch': 'de',
        'eng, fre': 'en',
        'nob': 'no',
        'nn': 'nn',
        'grc': 'grc',
        'Greek, Modern (1453-)': 'el',
      }.entries) {
        expect(languageCode(text), code, reason: text);
      }
    });

    test('of nothing in particular is nothing', () {
      for (final text in [
        null, '', ' ', 'und', 'mul', 'zxx', '|||', 'xx', 'x-klingon', 'book',
        '9780441013593', //
      ]) {
        expect(languageCode(text), isNull, reason: '$text');
      }
    });

    test('of several is the first, or only one that stands alone', () {
      expect(firstLanguage(['?', 'eng', 'fre']), 'en');
      expect(onlyLanguage(['eng', 'en']), 'en');
      expect(onlyLanguage(['eng', 'fre']), isNull);
      expect(onlyLanguage([]), isNull);
    });
  });

  // Both ends turn names into codes, and a different answer would show as a
  // language that changes when it is synced.
  test('the server has the same table', () {
    final rust = File('../server/src/language.rs').readAsStringSync();
    List<String> words(String constant) => RegExp(
          'const $constant: &str = "\\\\?\\n?([^"]*)"',
        ).firstMatch(rust)![1]!.trim().split(RegExp(r'\s*\n\s*'));
    expect(words('LANGUAGES'), languageTable.trim().split('\n'));
    expect(words('THREE_LETTERS').join(' '),
        threeLetterLanguages.trim().replaceAll('\n', ' '));
  });

  group('in a library', () {
    late Directory dir;
    late Directory source;
    late LibraryRepository repo;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('vellum_language');
      source = Directory.systemTemp.createTempSync('vellum_language_source');
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
    });
    tearDown(() async {
      await repo.db.close();
      dir.deleteSync(recursive: true);
      source.deleteSync(recursive: true);
    });

    // With a cover, so attaching a file does not go looking for one.
    Future<void> add(String id, {String? language}) =>
        repo.db.into(repo.db.books).insert(BooksCompanion.insert(
              id: id,
              title: id,
              coverPath: const Value('covers/x.jpg'),
              language: Value(language),
              updatedAt: Value(DateTime.utc(2026)),
              needsPush: const Value(false),
            ));
    Future<Book> book(String id) async => (await repo.watchBook(id).first)!;

    test('an EPUB says which', () {
      String? of(List<String> languages, {String prefix = ''}) =>
          EpubBook.languageIn(writeTinyEpub(source,
                  languages: languages, opfPrefix: prefix)
              .path);
      expect(of(['ro-RO']), 'ro');
      expect(of(['und', 'fr'], prefix: 'opf:'), 'fr');
      expect(of([]), isNull);
      final junk = File('${source.path}/junk.epub')..writeAsStringSync('junk');
      expect(EpubBook.languageIn(junk.path), isNull);
      expect(EpubBook.languageIn('${source.path}/missing.epub'), isNull);
    });

    test('attaching an EPUB fills it in, unless somebody has answered',
        () async {
      final epub = writeTinyEpub(source, languages: ['ro']).path;
      await add('unsaid');
      await add('said', language: 'en');
      await add('taken away', language: '');
      for (final id in ['unsaid', 'said', 'taken away']) {
        await repo.files.attachFile(id, epub);
      }
      expect((await book('unsaid')).language, 'ro');
      expect((await book('said')).language, 'en');
      expect((await book('taken away')).language, '');
    });

    test('books already here are filled in without counting as edited',
        () async {
      for (final (id, language) in [
        ('unsaid', null),
        ('said', 'en'),
        ('taken away', ''),
        ('mute', null),
        ('no file', null),
      ]) {
        await add(id, language: language);
        if (id == 'no file') continue;
        final name = '${id.replaceAll(' ', '_')}.epub';
        writeTinyEpub(Directory('${dir.path}/files')..createSync(),
            name: name, languages: [if (id != 'mute') 'ro']);
        await repo.db.into(repo.db.bookFiles).insert(
            BookFilesCompanion.insert(
                id: id,
                bookId: id,
                format: 'epub',
                path: 'files/$name',
                sizeBytes: 1,
                sha256: id));
      }
      await repo.files.fillLanguagesFromEpubs();
      expect({
        for (final b in await repo.db.select(repo.db.books).get())
          b.id: b.language,
      }, {
        'unsaid': 'ro',
        'said': 'en',
        'taken away': '',
        'mute': null,
        'no file': null,
      });
      expect((await book('unsaid')).needsPush, isFalse);
      expect((await book('unsaid')).updatedAt.toUtc(), DateTime.utc(2026));
    });

    test('editing sets it, takes it away, or leaves it', () async {
      await add('b', language: 'en');
      await repo.updateBookDetails('b', title: 'b');
      expect((await book('b')).language, 'en');
      await repo.updateBookDetails('b', title: 'b', language: const Value('ro'));
      expect((await book('b')).language, 'ro');
      expect((await book('b')).needsPush, isTrue);
      await repo.updateBookDetails('b', title: 'b', language: const Value(''));
      expect((await book('b')).language, '');
    });

    test('going back to the defaults restores one the source gave', () async {
      await add('b', language: 'en');
      Future<String?> revertedFrom(Map<String, Object?> source) async {
        await (repo.db.update(repo.db.books)).write(BooksCompanion(
            language: const Value('en'),
            sourceMetadata: Value(jsonEncode({'title': 'b', ...source}))));
        await repo.writes.revertToDefault(await book('b'));
        return (await book('b')).language;
      }

      expect(await revertedFrom({'language': 'ro'}), 'ro');
      expect(await revertedFrom({}), 'en',
          reason: 'it was not looked up, so there is nothing to go back to');
    });

    test('a book added from a search has it, and can go back to it', () async {
      final id = await repo.writes.addFromSearch(const BookSearchResult(
          workKey: '', title: 'Maitreyi', language: 'ro'));
      expect((await book(id)).language, 'ro');
      await repo.updateBookDetails(id,
          title: 'Maitreyi', language: const Value('en'));
      await repo.writes.revertToDefault(await book(id));
      expect((await book(id)).language, 'ro');
    });

    test('the ones in use are those of books in the library', () async {
      await add('a', language: 'ro');
      await add('b', language: 'ro');
      await add('c', language: '');
      await add('d');
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'wished',
          title: 'wished',
          language: const Value('fr'),
          status: const Value('wishlist')));
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'trashed',
          title: 'trashed',
          language: const Value('de'),
          deletedAt: Value(DateTime.utc(2026))));
      expect(await repo.queries.languagesInUse(), ['ro']);
    });
  });
}
