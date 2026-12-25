// What a photo says against what the room says stands there: which leftover
// spines become a question, and which are only counted as unread.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/physical/photo/seen_shelf.dart';
import 'package:vellum/physical/photo/shelf_check.dart';

const _library = {
  'aisle': ('Centaur Aisle', 'Piers Anthony'),
  'ogre': ('Ogre, Ogre', 'Piers Anthony'),
  'swords': ('The Swords Trilogy', 'Michael Moorcock'),
  'storm': ('Stormbringer', 'Michael Moorcock'),
  'grass': ('Grass', 'Sheri S. Tepper'),
  'duck': ('The Fat Duck Cookbook', 'Heston Blumenthal'),
  'veg': ('The Vegetable Cookbook', 'Heston Blumenthal'),
};

Book _book(String id, String title) => Book(
      id: id, title: title, needsPush: true, syncExcluded: false, //
      readerNotesNeedsPush: false, statusNeedsPush: false,
      statusInferred: false, needsProgressPush: false, status: 'unread',
      readCount: 0, createdAt: DateTime(2026), updatedAt: DateTime(2026),
    );

SeenBook _spine(String text, [double sure = 0.9]) => SeenBook(
      box: const PhotoBox(0, 0, 30, 300),
      text: text,
      readings: [LineReading.of([for (final w in text.split(' ')) (w, sure)])!],
    );

ShelfCheck _check(List<SeenBook> spines, {Set<String> expected = const {}}) =>
    ShelfCheck.of(
      SeenPhoto(width: 600, height: 300, by: SeenBy.device, shelves: [
        SeenShelf(box: const PhotoBox(0, 0, 600, 300), books: spines),
      ]),
      [for (final e in _library.entries) _book(e.key, e.value.$1)],
      {for (final e in _library.entries) e.key: [e.value.$2]},
      expected: expected,
    );

void main() {
  test('half a title and the author point at the expected book', () {
    final seen = _spine('CENTAUR PIERS ANTHONY');
    final check = _check([seen], expected: {'aisle', 'grass'});
    expect(check.stateOf(seen), SpineState.unsure, reason: 'never settled');
    expect(check.expectedFor(seen)?.id, 'aisle');
    expect(check.candidatesFor(seen).first.id, 'aisle');
  });

  test('the author alone is enough for one expected book, not for two', () {
    final seen = _spine('MICHAEL MOORCOCK');
    expect(_check([seen], expected: {'swords', 'grass'}).expectedFor(seen)?.id,
        'swords');
    expect(_check([seen], expected: {'swords', 'storm'}).expectedFor(seen),
        isNull);
    // As a recogniser has it.
    final torn = _spine('ichaet Moorcock');
    expect(_check([torn], expected: {'swords'}).expectedFor(torn)?.id, 'swords');
    expect(_check([torn]).stateOf(torn), SpineState.unread);
  });

  test('a book that was seen is not asked about again', () {
    final storm = _spine('STORMBRINGER MICHAEL MOORCOCK');
    final other = _spine('MICHAEL MOORCOCK');
    final check =
        _check([storm, other], expected: {'swords', 'storm'});
    expect(check.bookOf(storm)?.id, 'storm');
    expect(check.expectedFor(other)?.id, 'swords');
    // Nor once somebody says another spine is it.
    check.settle(storm, _book('swords', 'The Swords Trilogy'));
    expect(check.expectedFor(other), isNull);
    expect(check.stateOf(other), SpineState.unread);
  });

  test('another title by the same author is no question', () {
    final seen = _spine('SPLIT INFINITY PIERS ANTHONY');
    expect(_check([seen], expected: {'aisle'}).expectedFor(seen), isNull);
  });

  test('a word many titles have says nothing about which', () {
    final seen = _spine('THE DECADENT COOKBOOK');
    expect(_check([seen], expected: {'duck'}).expectedFor(seen), isNull);
  });

  test('without a room there is no such question', () {
    final seen = _spine('MICHAEL MOORCOCK');
    final check = _check([seen]);
    expect(check.expectedFor(seen), isNull);
    expect(check.stateOf(seen), SpineState.unread);
  });

  test('only what says enough is listed as not in the library', () {
    final states = {
      for (final text in [
        'GARDENS OF THE MOON', 'STEVEN ERIKSON', //
        'PIERS ANTHONY', 'MOORCOCK 345-29770', 'PENGUIN BOOKS', '0-486-43722-1',
      ])
        text: _spine(text),
    };
    final check = _check([...states.values]);
    expect([
      for (final MapEntry(key: text, value: seen) in states.entries)
        if (check.stateOf(seen) == SpineState.unknown) text,
    ], ['GARDENS OF THE MOON', 'STEVEN ERIKSON']);
  });

  test('after "none of these" it can be added', () {
    final seen = _spine('MICHAEL MOORCOCK');
    final check = _check([seen], expected: {'swords'})..settle(seen, null);
    expect(check.stateOf(seen), SpineState.unknown);
  });
}
