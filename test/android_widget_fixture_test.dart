import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:trackstudy/data/database.dart';
import 'package:trackstudy/data/local_repository.dart';
import 'package:trackstudy/domain/planning.dart';
import 'package:trackstudy/presentation/schedule_layout.dart';
import 'package:uuid/uuid.dart';

void main() {
  test('widget fixture projects planning data through the Dart repository', () {
    final path = Platform.environment['TRACKSTUDY_WIDGET_FIXTURE'];
    final temp =
        path == null
              ? Directory.systemTemp.createTempSync('trackstudy-widget')
              : Directory(path)
          ..createSync(recursive: true);
    if (path == null) addTearDown(() => temp.deleteSync(recursive: true));
    final day = LocalDate.parse(
      Platform.environment['TRACKSTUDY_WIDGET_DAY'] ?? '2026-12-12',
    );
    final date = LocalDate.key(day);
    final oldDay = LocalDate.key(DateTime(day.year, day.month, day.day - 7));
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.open(p.join(temp.path, 'planning.sqlite'))),
      clock: () => day,
    );
    addTearDown(repo.close);
    const uuid = Uuid();

    String recurring(
      String title,
      int start,
      int end,
      ScheduleColour colour, {
      int? weekday,
    }) {
      final id = uuid.v4();
      repo.saveSchedule(
        ScheduleBlock(
          id: id,
          title: title,
          weekday: weekday ?? day.weekday,
          startMinute: start,
          endMinute: end,
          colour: colour,
        ),
      );
      return id;
    }

    recurring('Midnight review', 0, 1, ScheduleColour.yellow);
    recurring('Read research', 552, 643, ScheduleColour.blue);
    recurring('Parallel lab', 580, 621, ScheduleColour.orange);
    recurring('Last hour', 1380, 1440, ScheduleColour.red);
    repo.deleteSchedule(
      recurring('Deleted block', 550, 630, ScheduleColour.blue),
    );
    recurring(
      'Different weekday',
      551,
      631,
      ScheduleColour.green,
      weekday: day.weekday % 7 + 1,
    );

    final research = repo.addTodoTopic('Research');
    final computing = repo.addTodoTopic('Computing');
    final obsolete = repo.addTodoTopic('Obsolete');
    repo.addTodoTask(research, 'Draft outline');
    repo.addTodoTask(computing, 'Run experiment');
    String linked(String topic, String title) {
      final id = repo.addTodoTask(topic, title);
      repo.addTodayFromTodo(date, [id]);
      final item = repo.todayTasks(date).last.item.id;
      repo.saveTodayTime(item, date, 563, 600, ScheduleColour.green);
      return id;
    }

    final source = linked(research, 'Original title');
    repo.editTodoTask(source, 'Renamed linked task');
    repo.completeTodoTask(source);
    repo.deleteTodoTask(linked(research, 'Deleted task'));
    linked(obsolete, 'Deleted topic task');
    repo.deleteTodoTopic(obsolete);
    final rescheduled = repo.addTodayTask(date, 'Rescheduled task');
    repo.saveTodayTime(rescheduled, date, 30, 60, ScheduleColour.blue);
    repo.saveTodayTime(rescheduled, date, 612, 613, ScheduleColour.black);
    final standalone = repo.addTodayTask(date, 'Standalone task');
    repo.saveTodayTime(standalone, date, 625, 675, ScheduleColour.yellow);
    repo.setTodayCompleted(standalone, date, true);
    final removed = repo.addTodayTask(date, 'Removed membership');
    repo.saveTodayTime(removed, date, 550, 640, ScheduleColour.blue);
    repo.removeTodayTask(removed, date);
    repo.addTodayTask(date, 'Unscheduled task');
    final stale = repo.addTodayTask(oldDay, 'Last week only');
    repo.saveTodayTime(stale, oldDay, 555, 600, ScheduleColour.blue);

    String event(String title, String on, ScheduleColour colour) {
      final id = uuid.v4();
      repo.saveAcademicEvent(
        AcademicEvent(
          id: id,
          title: title,
          date: on,
          type: AcademicType.exam,
          colour: colour,
        ),
      );
      return id;
    }

    event('Deadline', date, ScheduleColour.red);
    event('Review', date, ScheduleColour.orange);
    event('Presentation', date, ScheduleColour.blue);
    event('Workshop', date, ScheduleColour.green);
    repo.deleteAcademicEvent(
      event('Deleted event', date, ScheduleColour.black),
    );
    event(
      'Next month',
      LocalDate.key(LocalDate.month(day, 1)),
      ScheduleColour.yellow,
    );
    repo.setPreference('theme', 'light');

    final blocks = scheduleForDate(repo, day)
      ..sort((a, b) {
        final start = a.startMinute.compareTo(b.startMinute);
        if (start != 0) return start;
        final end = a.endMinute.compareTo(b.endMinute);
        return end != 0 ? end : a.id.compareTo(b.id);
      });
    final events = repo.academicEvents(day);
    expect(blocks.map((block) => block.title), [
      'Midnight review',
      'Read research',
      'Renamed linked task',
      'Parallel lab',
      'Rescheduled task',
      'Standalone task',
      'Last hour',
    ]);
    expect(events.map((event) => event.title), [
      'Deadline',
      'Presentation',
      'Review',
      'Workshop',
    ]);
    if (path != null) {
      File(p.join(temp.path, 'planning.json')).writeAsStringSync(
        jsonEncode({
          'date': date,
          'theme': repo.preference('theme', 'system'),
          'blocks': [
            for (final block in blocks)
              [
                block.id,
                block.title,
                block.startMinute,
                block.endMinute,
                block.colour.name,
              ],
          ],
          'events': [
            for (final event in events)
              [LocalDate.parse(event.date).day, event.title, event.colour.name],
          ],
        }),
      );
    }
  });
}
