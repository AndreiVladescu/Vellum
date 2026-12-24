// How long a book was read is not how long a reader stood open: the time with
// the app off the screen, or with nobody turning pages, is not counted.
import 'dart:ui' show AppLifecycleState;

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/stats/reading_sitting.dart';
import 'package:vellum/stats/stats_queries.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late VellumDatabase db;
  late DateTime now;

  setUp(() async {
    db = VellumDatabase(NativeDatabase.memory());
    await db
        .into(db.books)
        .insert(BooksCompanion.insert(id: 'b', title: 'Dune'));
    now = DateTime(2026, 11, 1, 23);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() => db.close());

  ReadingSitting make() => ReadingSitting(db, 'b', clock: () => now);
  void later(int minutes) => now = now.add(Duration(minutes: minutes));

  Future<List<ReadingSession>> rows(ReadingSitting sitting) async {
    await sitting.settled;
    return (db.select(db.readingSessions)
          ..orderBy([(s) => OrderingTerm.asc(s.startedAt)]))
        .get();
  }

  test('reading straight through is one sitting, to the end', () async {
    final sitting = make()..open(page: 10);
    for (var page = 11; page <= 20; page++) {
      later(3);
      sitting.active(page: page);
    }
    later(3);
    sitting.close(page: 20);
    final row = (await rows(sitting)).single;
    expect((row.startPage, row.endPage), (10, 20));
    expect(ReadingStats.totalMinutes([row]), 33);
    expect((row.open, row.needsPush), (false, true));
  });

  for (final away in [
    [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused],
    [AppLifecycleState.inactive, AppLifecycleState.hidden], // a desktop, minimised
  ]) {
    test('the night with the app ${away.last.name} is not reading', () async {
      final sitting = make()..open(page: 10);
      later(8);
      sitting.active(page: 14);
      later(2);
      away.forEach(binding.handleAppLifecycleStateChanged);
      now = DateTime(2026, 11, 2, 8);
      for (final state in [
        ...away.reversed.skip(1),
        AppLifecycleState.resumed,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      later(5);
      sitting.close(page: 16);

      final all = await rows(sitting);
      expect([for (final s in all) ReadingStats.totalMinutes([s])], [10, 5]);
      expect([for (final s in all) (s.startPage, s.endPage)],
          [(10, 14), (14, 16)]);
      expect(all.map((s) => s.open), everyElement(isFalse));
    });
  }

  test('looking away for a minute does not split the sitting', () async {
    final sitting = make()..open(page: 10);
    later(5);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    later(1);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    later(5);
    sitting.close(page: 12);
    expect(ReadingStats.totalMinutes([(await rows(sitting)).single]), 11);
  });

  test('closed while the app is off the screen: over when it left', () async {
    final sitting = make()..open(page: 10);
    later(5);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    later(60);
    sitting.close(page: 10);
    expect(ReadingStats.totalMinutes([(await rows(sitting)).single]), 5);
  });

  test('a window left open counts ten minutes past the last page', () async {
    final sitting = make()..open(page: 10);
    later(10);
    sitting.active(page: 14);
    now = DateTime(2026, 11, 2, 8);
    sitting.close(page: 14);
    expect(ReadingStats.totalMinutes([(await rows(sitting)).single]), 20);
  });

  test('and turning a page in the morning starts another', () async {
    final sitting = make()..open(page: 10);
    later(10);
    sitting.active(page: 14);
    now = DateTime(2026, 11, 2, 8);
    sitting.active(page: 15);
    later(6);
    sitting.close(page: 17);
    final all = await rows(sitting);
    expect([for (final s in all) ReadingStats.totalMinutes([s])], [20, 6]);
    expect([for (final s in all) (s.startPage, s.endPage)],
        [(10, 14), (14, 17)]);
  });

  test('scrolling within a page counts, however long the page', () async {
    final sitting = make()..open(page: 1);
    for (var i = 0; i < 60; i++) {
      later(1);
      sitting.active();
    }
    sitting.close(page: 1);
    expect(ReadingStats.totalMinutes([(await rows(sitting)).single]), 60);
  });

  test('a page turn just before closing is kept', () async {
    final sitting = make()
      ..open(page: 1)
      ..active(page: 2)
      ..close(page: 2);
    expect((await rows(sitting)).single.endPage, 2);
  });

  test('a sitting says which device it was on', () async {
    SharedPreferences.setMockInitialValues({
      'settings.deviceId': 'this-one',
      'settings.deviceLabel': 'Desktop',
    });
    final sitting = make()
      ..open(page: 1)
      ..close(page: 2);
    final row = (await rows(sitting)).single;
    expect((row.deviceId, row.deviceLabel), ('this-one', 'Desktop'));
  });
}
