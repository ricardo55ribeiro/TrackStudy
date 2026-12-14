import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:trackstudy/application/study_controller.dart';
import 'package:trackstudy/data/database.dart';
import 'package:trackstudy/data/local_repository.dart';
import 'package:trackstudy/domain/planning.dart';
import 'package:trackstudy/domain/week.dart';
import 'package:trackstudy/presentation/schedule_layout.dart';
import 'package:trackstudy/sync/sync_engine.dart';
import 'package:trackstudy/sync/sync_store.dart';

import 'support/sync_fakes.dart';

const thursday = '2026-12-10', friday = '2026-12-11';

LocalStudyRepository memory({DateTime Function()? clock}) {
  final repository = LocalStudyRepository(
    StudyDatabase(sqlite3.openInMemory()),
    clock: clock ?? () => DateTime(2026, 12, 10, 9),
  );
  addTearDown(repository.close);
  return repository;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'dated selection keeps IDs, order, original task data and independent completion',
    () {
      final repo = memory();
      final topic = repo.addTodoTopic('Research');
      final linked = repo.addTodoTask(topic, 'Read');
      final same = repo.addTodoTask(topic, 'Read');
      final finished = repo.addTodoTask(topic, 'Finished');
      repo.completeTodoTask(finished);
      final standalone = repo.addTodayTask(thursday, ' Read ');
      final another = repo.addTodayTask(thursday, 'Read');
      expect(another, isNot(standalone));
      expect(
        repo.addTodayFromTodo(thursday, [linked, same, linked, finished]),
        2,
      );
      expect(repo.addTodayFromTodo(thursday, [linked]), 0);
      expect(repo.addTodayFromTodo(friday, [linked]), 1);
      expect(repo.todoTasks(topic).map((t) => t.id), [linked, same, finished]);
      var tasks = repo.todayTasks(thursday);
      expect(tasks.map((t) => t.title), List.filled(4, 'Read'));
      expect(tasks.map((t) => t.item.colour).toSet(), {ScheduleColour.black});
      expect(tasks.take(2).map((t) => t.item.id), [standalone, another]);
      final id = tasks[2].item.id;
      repo.editTodoTask(linked, 'Renamed');
      repo.completeTodoTask(linked);
      repo.setTodayCompleted(standalone, thursday, true);
      tasks = repo.todayTasks(thursday);
      expect(tasks.map((task) => task.completed), [true, false, true, false]);
      expect(tasks[2].title, 'Renamed');
      expect(repo.todayTasks(friday).single.completed, isFalse);
      repo.restoreTodoTask(linked);
      repo.setTodayCompleted(standalone, thursday, false);
      expect(
        repo.todayTasks(thursday).every((task) => !task.completed),
        isTrue,
      );
      repo.saveTodayTime(id, thursday, 541, 638, ScheduleColour.yellow);
      repo.removeTodayTask(id, thursday);
      repo.removeTodayTask(standalone, thursday);
      expect(repo.todoTask(linked)?.text, 'Renamed');
      expect(repo.addTodayFromTodo(thursday, [linked]), 1);
      final readded = repo.todayTasks(thursday).last.item;
      expect(readded.id, id);
      expect(readded.startMinute, isNull);
      expect(readded.colour, ScheduleColour.black);
      repo.deleteTodoTask(linked);
      expect(repo.todayTasks(friday), isEmpty);
      expect(repo.addTodayFromTodo(thursday, [linked]), 0);
      repo.deleteTodoTopic(topic);
      expect(repo.todayTasks(thursday).single.item.id, another);
    },
  );

  test(
    'time changes replace one dated projection and work with recurring overlaps',
    () {
      final repo = memory();
      final topic = repo.addTodoTopic('Research');
      final longTitle = List.filled(20, 'Read the paper').join(' ');
      final source = repo.addTodoTask(topic, longTitle);
      repo.addTodayFromTodo(thursday, [source]);
      final linked = repo.todayTasks(thursday).single.item.id;
      final standalone = repo.addTodayTask(thursday, 'Other work');
      final date = LocalDate.parse(thursday);
      const recurring = ScheduleBlock(
        id: '00000000-0000-4000-8000-000000000001',
        title: 'Lecture',
        weekday: 4,
        startMinute: 540,
        endMinute: 630,
      );
      repo.saveSchedule(recurring);
      for (final (start, end) in <(int?, int?)>[
        (null, 50),
        (23, null),
        (-1, 50),
        (60, 60),
        (60, 30),
        (1440, 1441),
      ]) {
        expect(
          () => repo.saveTodayTime(
            linked,
            thursday,
            start,
            end,
            ScheduleColour.black,
          ),
          throwsFormatException,
        );
      }
      repo.saveTodayTime(linked, thursday, 541, 628, ScheduleColour.orange);
      repo.saveTodayTime(standalone, thursday, 550, 629, ScheduleColour.green);
      final overlapping = scheduleForDate(repo, date);
      expect(layoutSchedule(overlapping).map((p) => p.lanes), [3, 3, 3]);
      expect(
        overlapping.whereType<TodayScheduleBlock>().first.title,
        longTitle,
      );
      expect(scheduleForDate(repo, LocalDate.parse(friday)), isEmpty);
      expect(
        scheduleForDate(
          repo,
          scheduleDate(Week.containing(date).shift(1), 4),
        ).map((b) => b.id),
        [recurring.id],
      );
      repo.saveTodayTime(linked, thursday, 1410, 1440, ScheduleColour.orange);
      repo.completeTodoTask(source);
      repo.editTodoTask(source, 'Final title');
      final block = scheduleForDate(repo, date)
          .whereType<TodayScheduleBlock>()
          .singleWhere((b) => b.task.item.id == linked);
      expect(
        (block.title, block.startMinute, block.endMinute, block.colour),
        ('Final title', 1410, 1440, ScheduleColour.orange),
      );
      expect(block.task.completed, isTrue);
      repo.saveTodayTime(linked, thursday, null, null, ScheduleColour.orange);
      expect(
        repo.todayTasks(thursday).first.item.colour,
        ScheduleColour.orange,
      );
      expect(
        scheduleForDate(
          repo,
          date,
        ).whereType<TodayScheduleBlock>().single.task.item.id,
        standalone,
      );
      repo.removeTodayTask(standalone, thursday);
      expect(scheduleForDate(repo, date).map((b) => b.id), [recurring.id]);
    },
  );

  test(
    'schema 11 upgrades in place and Today persists across open and close',
    () {
      final directory = Directory.systemTemp.createTempSync(
        'trackstudy-today-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final path = '${directory.path}/study.sqlite';
      var repo = LocalStudyRepository(StudyDatabase(sqlite3.open(path)));
      final topic = repo.addTodoTopic('Existing');
      final source = repo.addTodoTask(topic, 'Unchanged');
      final store = SyncStore(repo.database);
      final before = store.pendingRows('todo_tasks').single;
      repo.db.execute('DROP TABLE today_items; PRAGMA user_version=11');
      repo.close();
      repo = LocalStudyRepository(StudyDatabase(sqlite3.open(path)));
      expect(repo.db.select('PRAGMA user_version').single.values.single, 13);
      expect(SyncStore(repo.database).pendingRows('todo_tasks').single, before);
      expect(repo.todayTasks(thursday), isEmpty);
      repo.addTodayFromTodo(thursday, [source]);
      final id = repo.todayTasks(thursday).single.item.id;
      repo.saveTodayTime(id, thursday, 765, 855, ScheduleColour.blue);
      repo.close();
      repo = LocalStudyRepository(StudyDatabase.openExisting(path));
      addTearDown(repo.close);
      expect(repo.todayTasks(thursday).single.item.startMinute, 765);
      expect(repo.todayTasks(friday), isEmpty);
    },
  );

  test(
    'calendar changes notify inside a week, after resume and across year boundaries',
    () {
      var now = DateTime(2026, 12, 30, 23, 59);
      final repo = memory(clock: () => now);
      final c = StudyController(repo, clock: () => now, watchClock: false);
      addTearDown(c.dispose);
      repo.addTodayTask(c.todayDate, 'Wednesday plan');
      var changes = 0;
      c.addListener(() => changes++);
      c.checkClock();
      expect(changes, 0);
      now = DateTime(2026, 12, 31);
      c.checkClock();
      expect(changes, 1);
      expect(repo.todayTasks(c.todayDate).single.title, 'Wednesday plan');
      expect(() => c.requireCurrentDate('2026-12-30'), throwsFormatException);
      now = DateTime(2027, 1, 1);
      c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(c.todayDate, '2027-01-01');
      expect(c.current.key, '2026-12-28');
      now = DateTime(2027, 1, 4);
      c.checkClock();
      expect(c.current.key, '2027-01-04');
      expect(repo.todayTasks('2026-12-30').single.title, 'Wednesday plan');
      final sunday = DateTime(2026, 3, 29, 23, 59);
      expect(
        LocalDate.key(scheduleDate(Week.containing(sunday), DateTime.sunday)),
        '2026-03-29',
      );
      expect(
        LocalDate.key(
          scheduleDate(Week.containing(sunday).shift(1), DateTime.monday),
        ),
        '2026-03-30',
      );
    },
  );

  test(
    'backups preserve old dates, reject malformed rows and reconnect recovered sources',
    () {
      final repo = memory();
      final topic = repo.addTodoTopic('Research');
      final source = repo.addTodoTask(topic, 'Original');
      repo.addTodayFromTodo(thursday, [source]);
      final id = repo.todayTasks(thursday).single.item.id;
      repo.saveTodayTime(id, thursday, 20, 45, ScheduleColour.red);
      final standalone = repo.addTodayTask(thursday, 'Standalone');
      repo.setTodayCompleted(standalone, thursday, true);
      final backup = repo.exportJson();
      final legacy = jsonDecode(backup)..['version'] = 8;
      legacy['tables'].remove('today_items');
      repo.restoreJson(jsonEncode(legacy));
      expect(repo.todayTasks(thursday).length, 2);
      final malformed = jsonDecode(backup);
      malformed['tables']['today_items'][0]['plan_date'] = '2026-02-31';
      final before = repo
          .todayTasks(thursday)
          .map((task) => task.item.toMap())
          .toList();
      expect(
        () => repo.restoreJson(jsonEncode(malformed)),
        throwsFormatException,
      );
      expect(
        repo.todayTasks(thursday).map((task) => task.item.toMap()),
        before,
      );
      repo.deleteTodoTopic(topic);
      expect(repo.todayTasks(thursday).single.item.id, standalone);
      repo.addTodayTask(thursday, 'Not in backup');
      repo.restoreJson(backup);
      final restored = repo.todayTasks(thursday);
      expect(restored.map((task) => task.title), ['Original', 'Standalone']);
      expect(restored.first.item.id, isNot(id));
      expect(restored.first.source!.id, isNot(source));
      expect(restored.first.item.startMinute, 20);
      expect(restored.last.completed, isTrue);
      expect(repo.todoTask(source), isNull);
    },
  );

  test(
    'two offline clients converge, remove wins and explicit re-add resets the slot',
    () async {
      final a = memory(), b = memory(), cloud = FakeCloud();
      Future<void> sync(LocalStudyRepository r) => SyncEngine(
        SyncStore(r.database),
        cloud,
        backup: () async {},
      ).synchronize(account, project, () => true);
      final topic = a.addTodoTopic('Research');
      final source = a.addTodoTask(topic, 'Read');
      await sync(a);
      await sync(b);
      a.addTodayFromTodo(thursday, [source]);
      b.addTodayFromTodo(thursday, [source]);
      final aId = a.todayTasks(thursday).single.item.id;
      final bId = b.todayTasks(thursday).single.item.id;
      expect(aId, bId);
      final standalone = b.addTodayTask(thursday, 'Read');
      b.setTodayCompleted(standalone, thursday, true);
      cloud.missingToday = true;
      final pending = SyncStore(b.database).pending;
      await expectLater(sync(b), throwsFormatException);
      expect(SyncStore(b.database).pending, pending);
      cloud.missingToday = false;
      await sync(a);
      await sync(b);
      await sync(a);
      expect(a.todayTasks(thursday).map((task) => task.item.id), [
        aId,
        standalone,
      ]);
      expect(a.todayTasks(thursday).last.completed, isTrue);
      a.removeTodayTask(aId, thursday);
      b.saveTodayTime(aId, thursday, 630, 640, ScheduleColour.red);
      await sync(b);
      await sync(a);
      await sync(b);
      expect(b.todayTasks(thursday).single.item.id, standalone);
      expect(b.addTodayFromTodo(thursday, [source]), 1);
      await sync(b);
      await sync(a);
      final readded = a.todayTasks(thursday).last.item;
      expect(
        (readded.id, readded.colour, readded.startMinute),
        (aId, ScheduleColour.black, null),
      );
      b.saveTodayTime(aId, thursday, 641, 647, ScheduleColour.yellow);
      b.completeTodoTask(source);
      await sync(b);
      await sync(a);
      expect(a.todayTasks(thursday).last.completed, isTrue);
      expect(a.todayTasks(thursday).last.item.colour, ScheduleColour.yellow);
      b.restoreTodoTask(source);
      await sync(b);
      await sync(a);
      expect(a.todayTasks(thursday).last.completed, isFalse);
      a.deleteTodoTopic(topic);
      b.addTodayFromTodo(friday, [source]);
      await sync(a);
      await sync(b);
      await sync(a);
      expect(a.todayTasks(friday), isEmpty);
      expect(b.todayTasks(friday), isEmpty);
      expect(cloud.tables['today_items']!.length, 3);
      expect(SyncStore(b.database).pending, 0);
    },
  );

  test(
    'an observed removal can be re-added before a stale edit is received',
    () async {
      final a = memory(), b = memory(), c = memory(), cloud = FakeCloud();
      Future<void> sync(LocalStudyRepository r) => SyncEngine(
        SyncStore(r.database),
        cloud,
        backup: () async {},
      ).synchronize(account, project, () => true);
      final topic = a.addTodoTopic('Research');
      final source = a.addTodoTask(topic, 'Read');
      a.addTodayFromTodo(thursday, [source]);
      final id = a.todayTasks(thursday).single.item.id;
      await sync(a);
      await sync(b);
      await sync(c);
      a.removeTodayTask(id, thursday);
      await sync(a);
      await sync(b);
      expect(b.addTodayFromTodo(thursday, [source]), 1);
      c.saveTodayTime(id, thursday, 630, 640, ScheduleColour.red);
      await sync(c);
      expect(c.todayTasks(thursday), isEmpty);
      await sync(b);
      await sync(a);
      await sync(c);
      for (final repo in [a, b, c]) {
        final item = repo.todayTasks(thursday).single.item;
        expect(
          (item.id, item.startMinute, item.colour),
          (id, null, ScheduleColour.black),
        );
      }
    },
  );

  test(
    'backup replacement tombstones old cloud-only Today records on a full pull',
    () async {
      final local = memory(), remote = memory(), cloud = FakeCloud();
      Future<void> sync(LocalStudyRepository r) => SyncEngine(
        SyncStore(r.database),
        cloud,
        backup: () async {},
      ).synchronize(account, project, () => true);
      await sync(local);
      await sync(remote);
      final backup = local.exportJson();
      final omitted = remote.addTodayTask(thursday, 'Cloud-only item');
      await sync(remote);
      local.restoreJson(backup);
      await sync(local);
      await sync(remote);
      expect(local.todayTasks(thursday), isEmpty);
      expect(remote.todayTasks(thursday), isEmpty);
      expect(cloud.tables['today_items']![omitted]!['removed_at'], isNotNull);
    },
  );
}
