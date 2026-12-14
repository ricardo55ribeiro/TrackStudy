import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:trackstudy/data/database.dart';
import 'package:trackstudy/data/local_repository.dart';
import 'package:trackstudy/domain/planning.dart';
import 'package:trackstudy/domain/today.dart';
import 'package:trackstudy/sync/sync_engine.dart';
import 'package:trackstudy/sync/sync_store.dart';

import 'support/sync_fakes.dart';

const monday = '2028-02-28';
const tuesday = '2028-02-29';
const wednesday = '2028-03-01';
const thursday = '2028-03-02';

class Fixture {
  DateTime now = DateTime(2028, 2, 28, 10);
  late final LocalStudyRepository repo;

  Fixture([String? path]) {
    repo = LocalStudyRepository(
      StudyDatabase(path == null ? sqlite3.openInMemory() : sqlite3.open(path)),
      clock: () => now,
    );
    addTearDown(repo.close);
  }

  void advance(String date) {
    now = LocalDate.parse(date);
    String? cursor = '';
    while (cursor != null) {
      cursor = repo.reconcileToday(after: cursor);
    }
  }

  TodayTask task(String date) => repo.todayTasks(date).single;

  void complete(String date, [bool completed = true]) =>
      repo.setTodayCompleted(task(date).item.id, date, completed);

  String linked([String title = 'Read']) {
    final topic = repo.addTodoTopic('Research');
    final source = repo.addTodoTask(topic, title);
    repo.addTodayFromTodo(monday, [source]);
    return source;
  }
}

void main() {
  for (final linked in [false, true]) {
    test(
      'daily and retrospective answers keep their provenance, linked=$linked',
      () {
        final f = Fixture();
        final source = linked ? f.linked() : null;
        if (!linked) f.repo.addTodayTask(monday, 'Read');
        f.advance(wednesday);
        expect([monday, tuesday, wednesday].map((d) => f.task(d).completed), [
          false,
          false,
          false,
        ]);
        f.complete(wednesday);
        expect([monday, tuesday, wednesday].map((d) => f.task(d).completed), [
          false,
          false,
          true,
        ]);
        f.complete(tuesday);
        f.complete(tuesday, false);
        expect([monday, tuesday, wednesday].map((d) => f.task(d).completed), [
          false,
          false,
          true,
        ]);
        f.complete(wednesday, false);
        expect(f.task(wednesday).completed, isFalse);
        if (source != null) expect(f.repo.todoTask(source)!.completed, isFalse);
        f.advance(thursday);
        expect(f.task(thursday).completed, isFalse);
      },
    );

    test(
      'retrospective completion keeps later rows and no future rows, linked=$linked',
      () {
        final f = Fixture();
        if (linked) {
          f.linked();
        } else {
          f.repo.addTodayTask(monday, 'Read');
        }
        f.advance(wednesday);
        final wed = f.task(wednesday).item.id;
        f.complete(tuesday);
        expect([monday, tuesday, wednesday].map((d) => f.task(d).completed), [
          false,
          true,
          true,
        ]);
        f.complete(tuesday, false);
        expect(f.task(wednesday).completed, isFalse);
        final earliest = Fixture();
        if (linked) {
          earliest.linked();
        } else {
          earliest.repo.addTodayTask(monday, 'Read');
        }
        earliest.advance(wednesday);
        earliest.complete(monday);
        expect(
          [monday, tuesday, wednesday].map((d) => earliest.task(d).completed),
          [true, true, true],
        );
        f.complete(tuesday);
        f.advance(thursday);
        expect(f.task(wednesday).item.id, wed);
        expect(f.repo.todayTasks(thursday), isEmpty);
      },
    );
  }

  test(
    'carryover preserves lineage, preceding order and colour and clears times',
    () {
      final f = Fixture();
      final a = f.repo.addTodayTask(monday, 'Same');
      final b = f.repo.addTodayTask(monday, 'Same');
      final source = f.linked();
      final linked = f.repo.todayTasks(monday).last.item.id;
      final planned = f.repo.addTodayTask(tuesday, 'Manually planned');
      f.repo.reorderTodayTasks(
        monday,
        [linked, b, a],
        expectedOrder: [a, b, linked],
      );
      f.repo.saveTodayTime(b, monday, 600, 660, ScheduleColour.yellow);
      expect(f.repo.todayTasks(tuesday).single.item.id, planned);
      f.advance(tuesday);
      final items = f.repo.todayTasks(tuesday).map((t) => t.item).toList();
      expect(items.map((item) => item.logicalId), [planned, source, b, a]);
      expect(items.map((item) => item.startMinute), [null, null, null, null]);
      expect(items[2].colour, ScheduleColour.yellow);
      expect(f.repo.todayTasks(monday)[1].item.startMinute, 600);
      expect(items[2].id, todayOccurrenceId(b, tuesday));
      f.advance(tuesday);
      f.advance(monday);
      f.advance(tuesday);
      expect(
        f.repo.todayTasks(tuesday).map((t) => t.item.id),
        items.map((i) => i.id),
      );
      f.repo.removeTodayTask(items[2].id, tuesday);
      f.advance(wednesday);
      expect(f.repo.todayTasks(wednesday).map((t) => t.item.logicalId), [
        planned,
        source,
        a,
      ]);
    },
  );

  test(
    'a rejected stale reorder leaves both dates and task contents intact',
    () {
      final f = Fixture();
      final first = f.repo.addTodayTask(monday, 'First');
      final second = f.repo.addTodayTask(monday, 'Second');
      final third = f.repo.addTodayTask(monday, 'Added during drag');
      final other = f.repo.addTodayTask(tuesday, 'Other date');
      for (final ids in [
        [second, first],
        [second, first, other],
        [first, first, third],
      ]) {
        expect(
          () => f.repo.reorderTodayTasks(
            monday,
            ids,
            expectedOrder: [first, second],
          ),
          throwsFormatException,
        );
      }
      f.completeCurrent(first);
      f.repo.reorderTodayTasks(
        monday,
        [third, first, second],
        expectedOrder: [first, second, third],
      );
      expect(f.repo.todayTasks(monday).map((t) => (t.item.id, t.completed)), [
        (third, false),
        (first, true),
        (second, false),
      ]);
      expect(f.task(tuesday).item.id, other);
    },
  );

  test(
    'direct To-Do completion and restore affect the current and started plans',
    () {
      final f = Fixture();
      final source = f.linked();
      f.repo.addTodayFromTodo(thursday, [source]);
      f.advance(tuesday);
      f.repo.completeTodoTask(source);
      expect(f.task(monday).completed, isFalse);
      expect(f.task(tuesday).completed, isTrue);
      expect(f.task(thursday).completed, isFalse);
      expect(() => f.complete(thursday), throwsFormatException);
      f.advance(thursday);
      expect(f.repo.todayTasks(wednesday), isEmpty);
      expect(f.task(thursday).completed, isTrue);
      f.repo.restoreTodoTask(source);
      expect(f.task(tuesday).completed, isTrue);
      expect(f.task(thursday).completed, isFalse);
    },
  );

  for (final reverse in [false, true]) {
    test(
      'offline occurrences merge in either order, reverse=$reverse',
      () async {
        final a = Fixture(), b = Fixture(), cloud = FakeCloud();
        Future<void> sync(Fixture f) => SyncEngine(
          SyncStore(f.repo.database),
          cloud,
          backup: () async {},
          reconcileToday: f.repo.reconcileTodayForSync,
        ).synchronize(account, project, () => true);
        final source = a.linked();
        final standalone = a.repo.addTodayTask(monday, 'Read');
        await sync(a);
        await sync(b);
        a.advance(tuesday);
        b.advance(tuesday);
        final ids = a.repo.todayTasks(tuesday).map((t) => t.item.id).toList();
        expect(b.repo.todayTasks(tuesday).map((t) => t.item.id), ids);
        a.repo.setTodayCompleted(ids.first, tuesday, true);
        a.repo.setTodayCompleted(ids.last, tuesday, true);
        b.repo.reorderTodayTasks(
          tuesday,
          ids.reversed.toList(),
          expectedOrder: ids,
        );
        b.repo.saveTodayTime(
          ids.last,
          tuesday,
          5,
          25,
          ScheduleColour.green,
          text: 'Renamed',
        );
        final installers = reverse ? [b, a] : [a, b];
        for (var pass = 0; pass < 3; pass++) {
          for (final install in installers) {
            await sync(install);
          }
        }
        for (final f in [a, b]) {
          final tasks = f.repo.todayTasks(tuesday);
          expect(tasks.map((t) => t.item.logicalId), [standalone, source]);
          expect(tasks.map((t) => t.completed), [true, true]);
          expect(tasks.first.item.startMinute, 5);
          expect(tasks.first.title, 'Renamed');
          expect(SyncStore(f.repo.database).pending, 0);
        }
        expect(cloud.tables['today_items']!.length, 4);
      },
    );

    test(
      'completion before rollover suppresses stale unedited copies, reverse=$reverse',
      () async {
        final a = Fixture(), b = Fixture(), cloud = FakeCloud();
        Future<void> sync(Fixture f) => SyncEngine(
          SyncStore(f.repo.database),
          cloud,
          backup: () async {},
          reconcileToday: f.repo.reconcileTodayForSync,
        ).synchronize(account, project, () => true);
        a.repo.addTodayTask(monday, 'Read');
        await sync(a);
        await sync(b);
        a.complete(monday);
        a.advance(wednesday);
        b.advance(wednesday);
        expect(b.task(tuesday).completed, isFalse);
        final installers = reverse ? [b, a] : [a, b];
        for (var pass = 0; pass < 3; pass++) {
          for (final f in installers) {
            await sync(f);
          }
        }
        for (final f in [a, b]) {
          expect(f.task(monday).completed, isTrue);
          expect(f.repo.todayTasks(tuesday), isEmpty);
          expect(f.repo.todayTasks(wednesday), isEmpty);
          expect(SyncStore(f.repo.database).pending, 0);
        }
      },
    );
  }

  test(
    'format 10 and file reopen preserve lineage, removals and provenance',
    () {
      final dir = Directory.systemTemp.createTempSync('trackstudy-carry-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/study.sqlite';
      final f = Fixture(path);
      final root = f.repo.addTodayTask(monday, 'Read');
      f.advance(wednesday);
      f.complete(tuesday);
      final backup = f.repo.exportJson();
      expect(jsonDecode(backup)['version'], 10);
      final reopened = Fixture(path);
      reopened.advance(wednesday);
      expect(reopened.task(wednesday).completed, isTrue);
      final restored = Fixture();
      restored.repo.restoreJson(backup);
      restored.advance(wednesday);
      expect(restored.task(wednesday).item.logicalId, root);
      expect(restored.task(wednesday).completed, isTrue);
      restored.complete(tuesday, false);
      expect(restored.task(wednesday).completed, isFalse);
      restored.repo.removeTodayTask(
        restored.task(wednesday).item.id,
        wednesday,
      );
      restored.advance(thursday);
      expect(restored.repo.todayTasks(thursday), isEmpty);
    },
  );
  test(
    'populated schema 12 preserves active rows, source snapshots and sync metadata',
    () {
      final dir = Directory.systemTemp.createTempSync('trackstudy-schema12-');
      final path = '${dir.path}/study.sqlite';
      addTearDown(() => dir.deleteSync(recursive: true));
      final old = LocalStudyRepository(
        StudyDatabase(sqlite3.open(path)),
        clock: () => DateTime(2028, 2, 28, 9),
      );
      final topic = old.addTodoTopic('Legacy');
      final task = old.addTodoTask(topic, 'Linked');
      old.addTodayFromTodo(monday, [task]);
      old.addTodayTask(monday, 'Historical');
      old.addTodayTask(wednesday, 'Future');
      final id = old.todayTasks(monday).first.item.id;
      old.saveTodayTime(id, monday, 600, 660, ScheduleColour.red);
      old.completeTodoTask(task);
      old.db.execute('''
DROP TRIGGER today_lineage_insert;
DROP TRIGGER today_lineage_immutable;
DROP INDEX today_logical_date;
DROP INDEX today_rollover_dates;
DROP INDEX today_standalone_lineage;
ALTER TABLE today_items DROP COLUMN lineage;
ALTER TABLE today_items DROP COLUMN carry_enabled;
ALTER TABLE today_items DROP COLUMN manual;
ALTER TABLE today_items DROP COLUMN legacy_completed_at;
ALTER TABLE today_items DROP COLUMN decision;
ALTER TABLE today_items DROP COLUMN field_versions;
ALTER TABLE todo_tasks DROP COLUMN today_decisions;
PRAGMA user_version=12;
''');
      final pending = old.db
          .select('SELECT * FROM sync_records')
          .map((r) => Map.of(r))
          .toList();
      old.close();

      final fresh = Fixture(path);
      fresh.now = DateTime(2028, 2, 29);
      expect(
        fresh.repo.db.select('PRAGMA user_version').single.values.single,
        13,
      );
      expect(
        fresh.repo.db
            .select('SELECT * FROM sync_records')
            .map((r) => Map.of(r)),
        pending,
      );
      expect(
        fresh.repo.db.select('PRAGMA integrity_check').single.values.single,
        'ok',
      );
      expect(fresh.repo.db.select('PRAGMA foreign_key_check'), isEmpty);
      final linked = fresh.repo.todayTasks(monday).first;
      expect(
        (linked.item.id, linked.item.startMinute, linked.completed),
        (id, 600, true),
      );
      fresh.advance(tuesday);
      expect(fresh.repo.todayTasks(tuesday), isEmpty);
      fresh.advance(thursday);
      expect(fresh.task(thursday).title, 'Future');
    },
  );

  test(
    'format 9 import carries the current plan and freezes past linked completion',
    () {
      final f = Fixture();
      final source = f.linked();
      f.repo.completeTodoTask(source);
      f.repo.addTodayTask(monday, 'Legacy unfinished');
      f.repo.addTodayTask(tuesday, 'Upgrade day unfinished');
      final backup = jsonDecode(f.repo.exportJson()) as Map;
      backup['version'] = 9;
      for (final row in backup['tables']['today_items'] as List) {
        for (final key in [
          'lineage',
          'carry_enabled',
          'manual',
          'legacy_completed_at',
          'decision',
          'field_versions',
        ]) {
          (row as Map).remove(key);
        }
      }
      for (final row in backup['tables']['todo_tasks'] as List) {
        (row as Map).remove('today_decisions');
      }
      final restored = Fixture();
      restored.now = LocalDate.parse(tuesday);
      restored.repo.restoreJson(jsonEncode(backup));
      expect(restored.repo.todayTasks(monday).first.completed, isTrue);
      restored.advance(tuesday);
      restored.advance(wednesday);
      expect(restored.task(wednesday).title, 'Upgrade day unfinished');
    },
  );

  test('backup sync removes a completion learned after the restore', () async {
    final a = Fixture(), b = Fixture(), cloud = FakeCloud();
    Future<void> sync(Fixture f) => SyncEngine(
      SyncStore(f.repo.database),
      cloud,
      backup: () async {},
    ).synchronize(account, project, () => true);
    final linked = a.linked();
    final standalone = a.repo.addTodayTask(monday, 'Standalone');
    await sync(a);
    await sync(b);
    final backup = a.repo.exportJson();
    b.repo.completeTodoTask(linked);
    b.repo.setTodayCompleted(standalone, monday, true);
    await sync(b);
    a.repo.restoreJson(backup);
    await sync(a);
    await sync(b);
    expect(b.repo.todoTask(linked)!.completed, isFalse);
    expect(b.repo.todayTasks(monday).map((t) => t.completed), [false, false]);
    expect(SyncStore(a.repo.database).pending, 0);
    expect(SyncStore(b.repo.database).pending, 0);
  });
}

extension on Fixture {
  void completeCurrent(String id) => repo.setTodayCompleted(id, monday, true);
}
