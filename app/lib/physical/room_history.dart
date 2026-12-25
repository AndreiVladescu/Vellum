/// Undo and redo for a room.
///
/// **Rows, not inverse operations.** A step is what the room's rows looked like
/// before and after one thing a person did, whatever that touched: the book
/// that was dragged, the stack that fell because of it, the copy a removal
/// deleted. Going back writes the "before" of exactly those rows. An action
/// added to the editor later needs no undo code of its own, only to run inside
/// `LayoutRepository.recordStep`.
///
/// In memory, and only for a room that is open: the history starts when the
/// room is opened and is gone when it is closed.
library;

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../data/database.dart';
import '../data/physical_service.dart';
import 'layout_repository.dart';

typedef _Row = Map<String, Object?>;

/// One row a step changed; null is "there was no such row".
typedef _RowChange = ({_RoomTable table, String id, _Row? was, _Row? now});

/// A copy that went with its placement, and everything that hung off it.
typedef _LostCopy = ({_Row copy, List<_Row> loans, List<_Row> photos});

/// The tables a room's own rows live in, in the order they can be restored.
enum _RoomTable {
  shelves('physical_shelves'),
  props('room_props'),
  placements('book_placements');

  const _RoomTable(this.sql);
  final String sql;

  TableInfo<Table, Object?> of(VellumDatabase db) => switch (this) {
        shelves => db.physicalShelves,
        props => db.roomProps,
        placements => db.bookPlacements,
      };
}

/// What one gesture or menu action changed.
class _Step {
  _Step(this.look, this.rows, this.copies, this.had);

  /// The room's own colours, when they changed.
  final ({_Row was, _Row now})? look;
  final List<_RowChange> rows;

  /// By copy id.
  final Map<String, _LostCopy> copies;

  /// Copies the step placed here that existed before it: they stood in another
  /// room, or nowhere. Going back takes them out of the room and leaves them in
  /// the library, where every other copy goes with its placement.
  final Set<String> had;

  /// Every copy the step placed, moved or took out.
  Set<String> get touched => {
        for (final row in rows)
          if (row.table == _RoomTable.placements)
            (row.was ?? row.now)!['copy_id']! as String,
      };

  /// See `joining` in `LayoutRepository.recordStep`.
  Object? joining;

  /// This step and the [later] one as a single one; null when the second took
  /// back all the first did.
  _Step? and(_Step later) {
    final rows = <(_RoomTable, String), _RowChange>{
      for (final row in this.rows) (row.table, row.id): row,
    };
    for (final row in later.rows) {
      final key = (row.table, row.id);
      final first = rows[key];
      if (first == null) {
        rows[key] = row;
      } else if (mapEquals(first.was, row.now)) {
        rows.remove(key);
      } else {
        rows[key] =
            (table: row.table, id: row.id, was: first.was, now: row.now);
      }
    }
    final was = look?.was ?? later.look?.was;
    final now = later.look?.now ?? look?.now;
    final changed = was != null && now != null && !mapEquals(was, now);
    if (rows.isEmpty && !changed) return null;
    return _Step(
      changed ? (was: was, now: now) : null,
      rows.values.toList(),
      {...later.copies, ...copies},
      {...had, ...later.had.difference(touched)},
    );
  }

  Iterable<String> get photoPaths => [
        for (final copy in copies.values)
          for (final photo in copy.photos) photo['path']! as String,
      ];
}

/// Everything a step can change, read in one go.
class _Snapshot {
  _Snapshot(this.look, this.tables, this.copies);

  final _Row look;
  final Map<_RoomTable, Map<String, _Row>> tables;
  final Map<String, _LostCopy> copies;

  /// The step from here to [after], or null when nothing changed.
  _Step? to(_Snapshot after) {
    final rows = <_RowChange>[];
    for (final table in _RoomTable.values) {
      final before = tables[table]!;
      final now = after.tables[table]!;
      for (final id in {...before.keys, ...now.keys}) {
        if (!mapEquals(before[id], now[id])) {
          rows.add((table: table, id: id, was: before[id], now: now[id]));
        }
      }
    }
    final look = mapEquals(this.look, after.look)
        ? null
        : (was: this.look, now: after.look);
    if (rows.isEmpty && look == null) return null;
    return _Step(look, rows, {
      for (final MapEntry(key: id, value: copy) in copies.entries)
        if (!after.copies.containsKey(id)) id: copy,
    }, {
      for (final (:table, id: _, :was, :now) in rows)
        if (table == _RoomTable.placements && was == null)
          if (now!['copy_id'] case final String copy
              when copies.containsKey(copy))
            copy,
    });
  }
}

/// The steps of one open room, for the buttons to listen to.
class RoomHistory extends ChangeNotifier {
  /// Far more than anyone walks back, and small: a step holds only the rows it
  /// changed.
  static const _most = 100;

  final _undo = <_Step>[];
  final _redo = <_Step>[];
  int _opens = 0;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void _changed() {
    if (_opens > 0) notifyListeners();
  }
}

/// Records and replays the steps of every open room. [LayoutRepository] owns
/// one; use it through there.
class RoomHistories {
  RoomHistories(this._layout, this._physical);

  final LayoutRepository _layout;
  final PhysicalService _physical;
  final _open = <String, RoomHistory>{};

  VellumDatabase get _db => _layout.db;

  static const _recordingKey = #vellumRoomStep;

  /// Whether the caller runs inside a step, whose photos must not be unlinked
  /// yet: going back needs them.
  bool get recording => Zone.current[_recordingKey] == this;

  /// Starts a room's history, or joins it: the same room can be open twice, by
  /// way of *Find my copy*.
  RoomHistory open(String environmentId) =>
      (_open[environmentId] ??= RoomHistory()).._opens += 1;

  void close(String environmentId) {
    final history = _open[environmentId];
    if (history == null || --history._opens > 0) return;
    _open.remove(environmentId);
    // Nobody waits for this, and the database may be closing too. What is left
    // behind is an unused file, which Library health sweeps.
    _forget([...history._undo, ...history._redo]).ignore();
    history.dispose();
  }

  Future<T> record<T>(
    String environmentId,
    Future<T> Function() change, {
    Object? joining,
    Set<String> bringing = const {},
  }) {
    if (recording) return change();
    return _inStep((dropped) async {
      final before = await _read(environmentId, bringing);
      final result = await change();
      final step = before.to(await _read(environmentId, bringing));
      final history = _open[environmentId];
      if (step != null) {
        if (history == null) {
          dropped.add(step);
        } else {
          final last = history._undo.lastOrNull;
          if (joining != null &&
              last?.joining == joining &&
              history._redo.isEmpty) {
            history._undo.removeLast();
            final both = last!.and(step);
            if (both != null) history._undo.add(both..joining = joining);
          } else {
            history._undo.add(step..joining = joining);
          }
          dropped.addAll(history._redo);
          history._redo.clear();
          if (history._undo.length > RoomHistory._most) {
            dropped.add(history._undo.removeAt(0));
          }
        }
      }
      return result;
    }, _open[environmentId]);
  }

  Future<bool> undo(String environmentId) =>
      _walk(environmentId, (h) => (from: h._undo, to: h._redo));

  Future<bool> redo(String environmentId) =>
      _walk(environmentId, (h) => (from: h._redo, to: h._undo));

  /// Takes back the newest step of one list, and puts what that changed on the
  /// other. Measured rather than assumed: a row that is gone meanwhile was not
  /// brought back, and must not be on the way forward either.
  ///
  /// A step that has nothing left to change is skipped, so a press of the
  /// button always does something if anything can be done.
  Future<bool> _walk(
    String environmentId,
    ({List<_Step> from, List<_Step> to}) Function(RoomHistory) lists,
  ) async {
    final history = _open[environmentId];
    if (history == null) return false;
    final (:from, :to) = lists(history);
    return _inStep((dropped) async {
      while (from.isNotEmpty) {
        final step = from.removeLast();
        dropped.add(step);
        final touched = step.touched;
        final before = await _read(environmentId, touched);
        await _goBack(environmentId, step);
        final made = before.to(await _read(environmentId, touched));
        if (made == null) continue;
        to.add(made);
        return true;
      }
      return false;
    }, history);
  }

  /// Runs [body] in one transaction, so a step lands whole or not at all and
  /// the room redraws once, not once a row.
  Future<T> _inStep<T>(
    Future<T> Function(List<_Step> dropped) body,
    RoomHistory? history,
  ) async {
    final dropped = <_Step>[];
    // Both lists change inside the transaction, so a step waiting for this one
    // to finish finds them right; a rollback puts them back as well.
    (List<_Step>, List<_Step>)? kept;
    try {
      final result = await runZoned(
        () => _db.transaction(() {
          kept = ([...?history?._undo], [...?history?._redo]);
          return body(dropped);
        }),
        zoneValues: {_recordingKey: this},
      );
      await _forget(dropped);
      return result;
    } catch (_) {
      if (kept case (final undo, final redo)) {
        history?._undo.replaceRange(0, history._undo.length, undo);
        history?._redo.replaceRange(0, history._redo.length, redo);
      }
      rethrow;
    } finally {
      history?._changed();
    }
  }

  Future<List<_Row>> _select(String sql, String environmentId) async => [
        for (final row in await _db
            .customSelect(sql, variables: [Variable(environmentId)]).get())
          row.data,
      ];

  /// The room, and the copies in [also] wherever they are.
  Future<_Snapshot> _read(String environmentId, Set<String> also) async {
    // Ids are UUIDs, but quoted all the same.
    final others =
        [for (final id in also) "'${id.replaceAll("'", "''")}'"].join(', ');
    // Every column, by name: one added to these tables later is undone too.
    final tables = <_RoomTable, Map<String, _Row>>{
      for (final table in _RoomTable.values)
        table: {
          for (final row in await _select(
              'SELECT * FROM ${table.sql} WHERE environment_id = ?'
              '${table == _RoomTable.placements && also.isNotEmpty ? ' OR copy_id IN ($others)' : ''}',
              environmentId))
            row['id']! as String: row,
        },
    };
    final placed = '(SELECT copy_id FROM book_placements '
        'WHERE environment_id = ?'
        '${also.isEmpty ? '' : ' UNION SELECT id FROM physical_copies WHERE id IN ($others)'})';
    final loans = await _select(
        'SELECT * FROM loans WHERE copy_id IN $placed', environmentId);
    final photos = await _select(
        'SELECT * FROM copy_photos WHERE copy_id IN $placed', environmentId);
    List<_Row> of(String copyId, List<_Row> rows) => [
          for (final row in rows)
            if (row['copy_id'] == copyId) row,
        ];
    return _Snapshot(
      (await _select(
            'SELECT wall_color, floor_color, room_surfaces '
            'FROM physical_environments WHERE id = ?',
            environmentId,
          ))
              .firstOrNull ??
          const {},
      tables,
      {
        for (final copy in await _select(
            'SELECT * FROM physical_copies WHERE id IN $placed',
            environmentId))
          copy['id']! as String: (
            copy: copy,
            loans: of(copy['id']! as String, loans),
            photos: of(copy['id']! as String, photos),
          ),
      },
    );
  }

  Future<void> _goBack(String environmentId, _Step step) async {
    final look = step.look;
    if (look != null) {
      await _update(_db.physicalEnvironments, environmentId, {
        for (final MapEntry(:key, :value) in look.was.entries)
          if (look.now[key] != value) key: value,
      });
    }
    // Anything that isn't as the step left it means the room changed some other
    // way since (a sync, another device), and what goes back may not fit in.
    var asLeft = true;
    final rooms = {environmentId};
    // What came goes first: a copy that was moved here stands in one place only,
    // and has to leave it before it can go back.
    for (final (:table, :id, :was, :now) in [
      for (final row in step.rows)
        if (row.was == null) row,
      for (final row in step.rows)
        if (row.was != null) row,
    ]) {
      if (was?['environment_id'] case final String room) rooms.add(room);
      final current = (await _db.customSelect(
        'SELECT * FROM ${table.sql} WHERE id = ?',
        variables: [Variable(id)],
      ).getSingleOrNull())
          ?.data;
      if (was == null) {
        if (current == null) {
          asLeft = false;
        } else {
          await _remove(table, id, keepCopy: step.had.contains(now!['copy_id']));
        }
      } else if (now == null) {
        if (current != null || !await _restore(table, was, step.copies)) {
          asLeft = false;
        }
      } else {
        final changed = {
          for (final MapEntry(:key, :value) in was.entries)
            if (now[key] != value) key: value,
        };
        if (current == null ||
            changed.keys.any((column) => current[column] != now[column])) {
          asLeft = false;
        }
        if (current != null) await _update(table.of(_db), id, changed);
      }
    }
    if (step.rows.isEmpty) return;
    if (!asLeft) await _layout.settleRoom(environmentId);
    for (final room in rooms) {
      await _layout.markDirty(room);
    }
  }

  Future<void> _remove(
    _RoomTable table,
    String id, {
    required bool keepCopy,
  }) async {
    if (table != _RoomTable.placements || keepCopy) {
      await _db.customUpdate(
        'DELETE FROM ${table.sql} WHERE id = ?',
        variables: [Variable(id)],
        updates: {table.of(_db)},
        updateKind: UpdateKind.delete,
      );
      return;
    }
    final placement = await (_db.select(_db.bookPlacements)
          ..where((p) => p.id.equals(id)))
        .getSingle();
    await _layout.removePlacement(placement);
  }

  /// Puts a deleted row back. False when it can't be: its book was deleted
  /// since, or its copy already stands somewhere else, or it came from a room
  /// that is gone.
  Future<bool> _restore(
    _RoomTable table,
    _Row row,
    Map<String, _LostCopy> copies,
  ) async {
    if (table == _RoomTable.placements) {
      final copyId = row['copy_id']! as String;
      final elsewhere = await (_db.select(_db.bookPlacements)
            ..where((p) => p.copyId.equals(copyId)))
          .get();
      if (elsewhere.isNotEmpty) return false;
      final here = await (_db.select(_db.physicalCopies)
            ..where((c) => c.id.equals(copyId)))
          .getSingleOrNull();
      if (here == null) {
        final lost = copies[copyId];
        if (lost == null || !await _restoreCopy(lost)) return false;
      }
      if (await _layout.environment(row['environment_id']! as String) == null) {
        return false;
      }
    }
    await _insert(table.of(_db), row);
    return true;
  }

  /// Brings a deleted copy back under its own id, with its loans and photos.
  ///
  /// The tombstone is withdrawn, and every row is marked as waiting to go. That
  /// is right whether or not the deletion had been sent: a server that never
  /// heard of it finds nothing changed, and one that did takes the push of a
  /// deleted id as its return and drops its own tombstone.
  Future<bool> _restoreCopy(_LostCopy lost) async {
    final copyId = lost.copy['id']! as String;
    final book = await (_db.select(_db.books)
          ..where((b) => b.id.equals(lost.copy['book_id']! as String)))
        .getSingleOrNull();
    if (book == null) return false;
    await (_db.delete(_db.localDeletions)
          ..where((d) => d.bookId.equals(copyId) & d.kind.equals('copy')))
        .go();
    await _insert(_db.physicalCopies, {...lost.copy, 'needs_push': 1});
    for (final loan in lost.loans) {
      await _insert(_db.loans, {...loan, 'needs_push': 1});
    }
    for (final photo in lost.photos) {
      // Library health may have cleared the file away meanwhile.
      if (!await _physical.hasPhotoFile(photo['path']! as String)) continue;
      await _insert(_db.copyPhotos, {...photo, 'needs_push': 1});
    }
    return true;
  }

  Future<void> _insert(TableInfo<Table, Object?> table, _Row row) =>
      _db.customInsert(
        'INSERT OR IGNORE INTO ${table.actualTableName} '
        '(${row.keys.map((c) => '"$c"').join(', ')}) '
        'VALUES (${List.filled(row.length, '?').join(', ')})',
        variables: [for (final value in row.values) Variable(value)],
        updates: {table},
      );

  Future<void> _update(
    TableInfo<Table, Object?> table,
    String id,
    _Row columns,
  ) =>
      _db.customUpdate(
        'UPDATE ${table.actualTableName} SET '
        '${columns.keys.map((c) => '"$c" = ?').join(', ')} WHERE id = ?',
        variables: [
          for (final value in columns.values) Variable(value),
          Variable(id),
        ],
        updates: {table},
        updateKind: UpdateKind.update,
      );

  /// Unlinks the photos of copies nothing can bring back any more.
  Future<void> _forget(List<_Step> steps) async {
    final paths = {for (final step in steps) ...step.photoPaths};
    if (paths.isEmpty) return;
    for (final history in _open.values) {
      for (final step in [...history._undo, ...history._redo]) {
        paths.removeAll(step.photoPaths);
      }
    }
    await _physical.deleteUnusedPhotoFiles(paths);
  }
}
