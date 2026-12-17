import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:trackstudy/application/study_controller.dart';
import 'package:trackstudy/data/database.dart';
import 'package:trackstudy/data/local_repository.dart';
import 'package:trackstudy/domain/planning.dart';
import 'package:trackstudy/presentation/app.dart';
import 'package:trackstudy/presentation/today.dart';

import 'support/navigation.dart';

Finder key(String name) => find.byKey(ValueKey(name));
Finder field(String label) => find.widgetWithText(TextField, label);
Finder get addToToday => find.byTooltip('Add to Today');
Finder get addSelection => find.widgetWithText(FilledButton, 'Add');

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String label, String value) async {
  final input = field(label);
  await tap(tester, input);
  await tester.enterText(input, value);
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(input).controller!.text, value);
}

Future<void> launch(
  WidgetTester tester,
  StudyController study, {
  GlobalKey? capture,
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [
      repositoryProvider.overrideWithValue(study.repository),
      studyProvider.overrideWith((_) => study),
    ],
    child: RepaintBoundary(key: capture, child: const TrackStudyApp()),
  ),
);

Future<void> dragTodayRow(
  WidgetTester tester,
  String title,
  Offset end, {
  required bool android,
  bool cancel = false,
}) async {
  final start = tester.getCenter(find.text(title));
  final gesture = await tester.startGesture(
    start,
    kind: android ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
  );
  if (android) {
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 80));
  }
  for (var step = 1; step <= 12; step++) {
    await gesture.moveTo(
      Offset.lerp(start, Offset(start.dx, end.dy), step / 12)!,
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
  if (cancel) {
    await gesture.cancel();
  } else {
    await gesture.up();
  }
  await tester.pumpAndSettle();
}

Future<void> exerciseTodayReorder(
  WidgetTester tester,
  StudyController study, {
  required bool android,
}) async {
  final repo = study.repository;
  final date = study.todayDate;
  final a = repo.addTodayTask(date, 'First reorder task');
  final b = repo.addTodayTask(date, 'Second reorder task');
  final c = repo.addTodayTask(date, 'Third reorder task');
  repo.setTodayCompleted(b, date, true);
  Iterable<String> order() => repo.todayTasks(date).map((t) => t.item.id);
  study.refresh();
  await selectTab(tester, StudyTab.today);
  await dragTodayRow(
    tester,
    'First reorder task',
    tester.getCenter(addToToday),
    android: android,
  );
  expect(order(), [b, c, a]);
  await dragTodayRow(
    tester,
    'First reorder task',
    tester.getCenter(key(b)) + const Offset(0, 6),
    android: android,
    cancel: true,
  );
  expect(order(), [b, c, a]);
  await dragTodayRow(
    tester,
    'First reorder task',
    tester.getCenter(key(b)) + const Offset(0, 6),
    android: android,
  );
  expect(order(), [a, b, c]);
  expect(repo.todayTasks(date)[1].completed, isTrue);
  expect(
    tester.getTopLeft(addToToday).dy,
    greaterThanOrEqualTo(tester.getBottomLeft(key(c)).dy),
  );
  await tap(tester, find.text('Second reorder task'));
  expect(find.text('Save time'), findsOneWidget);
  await tap(tester, find.text('Cancel'));
}

Future<void> exerciseToday(
  WidgetTester tester,
  StudyController study, {
  Future<void> Function(String)? capture,
  bool live = false,
}) async {
  final repository = study.repository;
  final topic = repository.addTodoTopic('Research');
  final source = repository.addTodoTask(topic, 'Read research paper');
  final date = study.todayDate;
  await selectTab(tester, StudyTab.today);
  final screen = find.byType(TodayScreen);
  expect(
    find.descendant(of: screen, matching: find.text('Today')),
    findsOneWidget,
  );
  expect(key('today-reset'), findsOneWidget);
  expect(find.text('Add tasks for today using +'), findsNothing);
  expect(
    find.descendant(of: screen, matching: find.byType(CustomScrollView)),
    findsOneWidget,
  );
  expect(find.text('+'), findsOneWidget);
  expect(
    tester.getTopLeft(addToToday).dy,
    greaterThanOrEqualTo(tester.getBottomLeft(key('today-reset')).dy),
  );
  await capture?.call('empty');
  await tap(tester, addToToday);
  expect(find.text('Add from To-Do List'), findsNothing);
  expect(field('Search tasks'), findsNothing);
  await capture?.call('add-dialog');
  await tap(tester, key('today-select-$source'));
  await tap(tester, find.widgetWithText(FilledButton, 'Add'));
  final linked = repository.todayTasks(date).single.item.id;
  expect(
    tester.getTopLeft(addToToday).dy,
    greaterThan(tester.getBottomLeft(find.text('Read research paper')).dy),
  );
  await tap(tester, find.byTooltip('Add to Today'));
  await tap(tester, find.text('New daily task'));
  const solo =
      'Buy groceries after picking up the reading list from the library';
  await enter(tester, 'Task name', solo);
  await tap(tester, find.widgetWithText(FilledButton, 'Add'));
  final standalone = repository.todayTasks(date).last.item.id;
  await tap(tester, find.text('Read research paper'));
  await enter(tester, 'Start time', '09:01');
  await enter(tester, 'End time', '09:00');
  await tap(tester, find.text('Save time'));
  expect(find.text('Choose a start time before the end time.'), findsWidgets);
  await enter(tester, 'End time', '10:29');
  await tap(tester, key('today-colour-yellow'));
  await tap(tester, find.text('Save time'));
  final saved = repository.todayTasks(date).first.item;
  expect((saved.startMinute, saved.endMinute), (541, 629));
  expect(find.text('09:01 - 10:29'), findsOneWidget);
  await selectTab(tester, StudyTab.schedule);
  final projection = key('block-today:$linked');
  expect(projection, findsOneWidget);
  await tester.ensureVisible(projection);
  await tap(tester, projection);
  expect(field('Start time'), findsOneWidget);
  expect(field('Weekday'), findsNothing);
  await enter(tester, 'Start time', '09:07');
  await tap(tester, key('today-colour-green'));
  await tap(tester, find.text('Save time'));
  expect(repository.todayTasks(date).first.item.colour, ScheduleColour.green);
  expect(repository.schedule(DateTime.thursday), isEmpty);
  await selectTab(tester, StudyTab.today);
  expect(find.text('09:07 - 10:29'), findsOneWidget);
  final check = key('today-check-$linked');
  final firstPosition = tester.getTopLeft(check);
  await tap(tester, check);
  expect(tester.widget<Checkbox>(check).value, isTrue);
  expect(tester.getTopLeft(check), firstPosition);
  expect(
    tester.widget<Text>(find.text('Read research paper')).style!.decoration,
    TextDecoration.lineThrough,
  );
  final stamp = repository.todoTask(source)!.completedAt;
  await selectTab(tester, StudyTab.todo);
  if (live && !study.isInCompletionGrace(repository.todoTask(source)!)) {
    expect(key('finished-$topic'), findsOneWidget);
  } else {
    expect(key('task-check-$source'), findsOneWidget);
    expect(key('finished-$topic'), findsNothing);
  }
  if (!live) {
    await selectTab(tester, StudyTab.today);
    await selectTab(tester, StudyTab.todo);
    expect(key('task-check-$source'), findsOneWidget);
  }
  await tester.pump(Duration(seconds: live ? 5 : 4));
  expect(key('task-check-$source'), findsNothing);
  await tap(tester, key('finished-$topic'));
  expect(key('task-check-$source'), findsOneWidget);
  expect(repository.todoTask(source)!.completedAt, stamp);
  await selectTab(tester, StudyTab.today);
  expect(tester.widget<Checkbox>(check).value, isTrue);
  expect(tester.getTopLeft(check), firstPosition);
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    study.setTheme(mode);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await capture?.call(mode.name);
  }
  await tap(tester, check);
  expect(repository.todoTask(source)!.completed, isFalse);
  await tap(tester, check);
  await tap(tester, check);
  expect(repository.todoTask(source)!.completed, isFalse);
  await selectTab(tester, StudyTab.todo);
  await tap(tester, key('task-check-$source'));
  await selectTab(tester, StudyTab.today);
  expect(tester.widget<Checkbox>(check).value, isTrue);
  await tap(tester, find.text('09:07 - 10:29'));
  await tap(tester, find.text('Clear time'));
  expect(repository.todayTasks(date).first.item.startMinute, isNull);
  await selectTab(tester, StudyTab.schedule);
  expect(projection, findsNothing);
  await selectTab(tester, StudyTab.today);
  await tap(tester, find.text('Read research paper'));
  await tap(tester, find.text('Remove from Today'));
  expect(repository.todoTask(source)!.completed, isTrue);
  expect(repository.todayTasks(date).single.item.id, standalone);
  expect(find.text(solo), findsOneWidget);
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox());
}

void main() {
  testWidgets(
    'a touch scroll leaves order intact and a held drag scrolls the list',
    (tester) async {
      final now = DateTime(2026, 12, 10, 9);
      final repo = LocalStudyRepository(
        StudyDatabase(sqlite3.openInMemory()),
        clock: () => now,
      );
      addTearDown(repo.close);
      final study = StudyController(repo, clock: () => now, watchClock: false);
      final ids = [
        for (var index = 0; index < 60; index++)
          repo.addTodayTask(study.todayDate, 'Scroll task $index'),
      ];
      await launch(tester, study);
      await selectTab(tester, StudyTab.today);
      final list = find.descendant(
        of: find.byType(TodayScreen),
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(list).position;
      await tester.drag(find.text('Scroll task 3'), const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(repo.todayTasks(study.todayDate).map((t) => t.item.id), ids);
      position.jumpTo(0);
      await tester.pumpAndSettle();

      final start = tester.getCenter(find.text('Scroll task 0'));
      final bottom = tester.getBottomLeft(list).dy;
      final gesture = await tester.startGesture(start);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 80));
      for (var step = 1; step <= 12; step++) {
        await gesture.moveTo(
          Offset.lerp(start, Offset(start.dx, bottom - 6), step / 12)!,
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      for (var step = 0; step < 8; step++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(position.pixels, greaterThan(60));
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(repo.todayTasks(study.todayDate).map((t) => t.item.id), ids);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'reorder both directions and cancel a Today drag',
    (tester) async {
      final now = DateTime(2026, 12, 10, 9);
      final repo = LocalStudyRepository(
        StudyDatabase(sqlite3.openInMemory()),
        clock: () => now,
      );
      addTearDown(repo.close);
      final study = StudyController(repo, clock: () => now, watchClock: false);
      await launch(tester, study);
      await exerciseTodayReorder(
        tester,
        study,
        android: defaultTargetPlatform == TargetPlatform.android,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'Today works through the shell, To-Do grace and schedule on $platform',
      (tester) async {
        tester.view.physicalSize = Size(
          platform == TargetPlatform.android ? 320 : 1100,
          850,
        );
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final now = DateTime(2026, 12, 10, 9);
        final repo = LocalStudyRepository(
          StudyDatabase(sqlite3.openInMemory()),
          clock: () => now,
        );
        addTearDown(repo.close);
        final study = StudyController(
          repo,
          clock: () => now,
          watchClock: false,
        );
        await launch(tester, study);
        await tester.pumpAndSettle();
        await exerciseToday(tester, study);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets('a dialog remains pinned to its opening date across midnight', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 10, 23, 59);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    await launch(tester, study);
    await selectTab(tester, StudyTab.today);
    await tap(tester, addToToday);
    await tap(tester, find.text('New daily task'));
    await tester.enterText(field('Task name'), 'Stale draft');
    now = DateTime(2026, 12, 11);
    await tap(tester, find.widgetWithText(FilledButton, 'Add'));
    expect(find.text('The date changed. Reopen this dialog.'), findsWidgets);
    await tap(tester, find.text('Cancel'));
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(find.text('Friday, 11 December'), findsOneWidget);
    expect(repo.todayTasks('2026-12-10'), isEmpty);
    expect(repo.todayTasks('2026-12-11'), isEmpty);
  });

  testWidgets('day navigation crosses years, follows midnight and resets', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 31, 23, 59);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    repo.addTodayTask('2026-12-31', 'December plan');
    await launch(tester, study);
    await selectTab(tester, StudyTab.today);
    String dateLabel() => tester.widget<Text>(key('today-date')).data!;

    expect(dateLabel(), 'Thursday, 31 December');
    expect(find.text('December plan'), findsOneWidget);
    await tap(tester, find.byTooltip('Next day'));
    expect(dateLabel(), 'Friday, 1 January 2027');
    expect(find.text('December plan'), findsNothing);
    await tap(tester, find.byTooltip('Previous day'));
    expect(dateLabel(), 'Thursday, 31 December');
    await tap(tester, key('today-reset'));
    now = DateTime(2027, 1, 1);
    study.checkClock();
    await tester.pumpAndSettle();
    expect(dateLabel(), 'Friday, 1 January');
    expect(find.text('December plan'), findsOneWidget);

    await tap(tester, find.byTooltip('Previous day'));
    expect(dateLabel(), 'Thursday, 31 December 2026');
    now = DateTime(2027, 1, 2);
    study.checkClock();
    await tester.pumpAndSettle();
    expect(dateLabel(), 'Thursday, 31 December 2026');
    expect(find.text('December plan'), findsOneWidget);
    await tap(tester, key('today-reset'));
    expect(dateLabel(), 'Saturday, 2 January');
    now = DateTime(2027, 1, 3);
    study.checkClock();
    await tester.pumpAndSettle();
    expect(dateLabel(), 'Sunday, 3 January');

    await tap(tester, find.byTooltip('Next day'));
    await selectTab(tester, StudyTab.todo);
    await selectTab(tester, StudyTab.today);
    expect(dateLabel(), 'Sunday, 3 January');
    expect(repo.todayTasks('2026-12-31').single.title, 'December plan');
    for (final day in [1, 2, 3]) {
      expect(repo.todayTasks('2027-01-0$day').single.title, 'December plan');
    }
    expect(repo.todayTasks('2027-01-04'), isEmpty);
  });

  for (final (date, disabled) in [
    (DateTime(1900), 'Previous day'),
    (DateTime(9999, 12, 31), 'Next day'),
  ]) {
    testWidgets('Today stops at the supported calendar edge $date', (
      tester,
    ) async {
      final repo = LocalStudyRepository(
        StudyDatabase(sqlite3.openInMemory()),
        clock: () => date,
      );
      addTearDown(repo.close);
      final study = StudyController(repo, clock: () => date, watchClock: false);
      await launch(tester, study);
      await selectTab(tester, StudyTab.today);
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == disabled,
              ),
            )
            .onPressed,
        isNull,
      );
    });
  }

  testWidgets(
    'past and future plans retain their own schedules and dated completion',
    (tester) async {
      var now = DateTime(2027, 1, 3, 9);
      const past = '2027-01-02';
      const future = '2027-01-04';
      final repo = LocalStudyRepository(
        StudyDatabase(sqlite3.openInMemory()),
        clock: () => now,
      );
      addTearDown(repo.close);
      final study = StudyController(repo, clock: () => now, watchClock: false);
      final topic = repo.addTodoTopic('Research');
      final source = repo.addTodoTask(topic, 'Shared reading');
      await launch(tester, study);
      await selectTab(tester, StudyTab.today);

      for (final (date, arrow, label, title) in [
        (past, 'Previous day', 'Saturday, 2 January', 'Past draft'),
        (future, 'Next day', 'Monday, 4 January', 'Future draft'),
      ]) {
        await tap(tester, key('today-reset'));
        await tap(tester, find.byTooltip(arrow));
        expect(find.text(label), findsOneWidget);
        expect(find.text('Shared reading'), findsNothing);
        await tap(tester, addToToday);
        expect(find.text(label), findsWidgets);
        await tap(tester, key('today-select-$source'));
        await tap(tester, addSelection);
        await tap(tester, addToToday);
        expect(key('today-select-$source'), findsNothing);
        await tap(tester, find.text('New daily task'));
        await enter(tester, 'Task name', title);
        await tap(tester, addSelection);

        final standalone = repo.todayTasks(date).last.item.id;
        final check = key('today-check-$standalone');
        if (date == past) {
          await tap(tester, check);
          expect(repo.todayTasks(date).last.completed, isTrue);
          expect(repo.todoTask(source)!.completed, isFalse);
          await tap(tester, check);
        } else {
          expect(tester.widget<Checkbox>(check).onChanged, isNull);
        }
        expect(repo.todayTasks(date).last.completed, isFalse);
        await tap(tester, find.text(title));
        await tap(tester, find.text('Remove from Today'));
        expect(repo.todayTasks(date).single.item.todoTaskId, source);

        await tap(tester, find.text('Shared reading'));
        await enter(tester, 'Start time', '09:00');
        await enter(tester, 'End time', '10:00');
        await tap(tester, key('today-colour-green'));
        await tap(tester, find.text('Save time'));
        final item = repo.todayTasks(date).single.item;
        expect(
          (item.startMinute, item.endMinute, item.colour),
          (540, 600, ScheduleColour.green),
        );
      }
      expect(repo.todayTasks(study.todayDate), isEmpty);
      final futureId = repo.todayTasks(future).single.item.id;
      final pastId = repo.todayTasks(past).single.item.id;
      expect(
        tester.widget<Checkbox>(key('today-check-$futureId')).onChanged,
        isNull,
      );
      await tap(tester, key('today-reset'));
      await tap(tester, find.byTooltip('Previous day'));
      await tap(tester, key('today-check-$pastId'));
      expect(study.isInCompletionGrace(repo.todoTask(source)!), isTrue);
      expect(repo.todayTasks(past).single.completed, isTrue);
      expect(repo.todayTasks(future).single.completed, isFalse);

      final pastBlock = key('block-today:$pastId');
      final futureBlock = key('block-today:$futureId');
      await selectTab(tester, StudyTab.schedule);
      expect(pastBlock, findsNothing);
      await tap(tester, key('weekday-${DateTime.saturday}'));
      expect(pastBlock, findsOneWidget);
      expect(futureBlock, findsNothing);
      await tester.ensureVisible(pastBlock);
      await tap(tester, pastBlock);
      expect(find.text('Saturday, 2 January'), findsWidgets);
      await enter(tester, 'Start time', '09:30');
      await tap(tester, key('today-colour-yellow'));
      await tap(tester, find.text('Save time'));
      expect(repo.todayTasks(past).single.item.startMinute, 570);
      expect(repo.todayTasks(past).single.item.colour, ScheduleColour.yellow);
      expect(repo.todayTasks(future).single.item.startMinute, 540);

      now = DateTime(2027, 1, 4, 9);
      study.checkClock();
      await tester.pump(const Duration(seconds: 1));
      await tap(tester, key('weekday-${DateTime.monday}'));
      expect(futureBlock, findsOneWidget);
      await tap(tester, key('weekday-${DateTime.saturday}'));
      expect(pastBlock, findsNothing);
      now = DateTime(2027, 1, 11, 9);
      study.checkClock();
      await tester.pump(const Duration(seconds: 1));
      await tap(tester, key('weekday-${DateTime.monday}'));
      expect(futureBlock, findsNothing);
      await selectTab(tester, StudyTab.today);
      for (var day = 0; day < 7; day++) {
        await tap(tester, find.byTooltip('Previous day'));
      }
      expect(find.text('Monday, 4 January'), findsOneWidget);
      await tap(tester, find.text('Shared reading'));
      await tap(tester, find.text('Clear time'));
      expect(repo.todayTasks(future).single.item.startMinute, isNull);
      expect(repo.todayTasks(past).single.item.startMinute, 570);
      expect(repo.schedule(DateTime.monday), isEmpty);
      expect(repo.schedule(DateTime.saturday), isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('a browsed date keeps add and edit targets fixed at midnight', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 10, 23, 59);
    const planDate = '2026-12-09';
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    final topic = repo.addTodoTopic('Research');
    final source = repo.addTodoTask(topic, 'Add after midnight');
    repo.addTodayTask(planDate, 'Existing plan');
    await launch(tester, study);
    await selectTab(tester, StudyTab.today);
    await tap(tester, find.byTooltip('Previous day'));
    await tap(tester, addToToday);
    await tap(tester, key('today-select-$source'));
    now = DateTime(2026, 12, 11);
    await tap(tester, addSelection);
    expect(find.text('The date changed. Reopen this dialog.'), findsWidgets);
    await tap(tester, find.text('Cancel'));
    expect(
      tester.widget<Text>(key('today-date')).data,
      'Wednesday, 9 December',
    );
    expect(repo.todayTasks(planDate).single.title, 'Existing plan');

    await tap(tester, find.text('Existing plan'));
    await enter(tester, 'Start time', '09:00');
    await enter(tester, 'End time', '10:00');
    now = DateTime(2026, 12, 12);
    await tap(tester, find.text('Save time'));
    expect(find.text('The date changed. Reopen this dialog.'), findsWidgets);
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Remove from Today'),
          )
          .onPressed,
      isNull,
    );
    await tap(tester, find.text('Cancel'));
    expect(repo.todayTasks(planDate).single.item.startMinute, isNull);
    expect(repo.todayTasks('2026-12-11').single.title, 'Existing plan');
    expect(repo.todayTasks('2026-12-12').single.title, 'Existing plan');
    await tap(tester, addToToday);
    await tap(tester, key('today-select-$source'));
    await tap(tester, addSelection);
    expect(repo.todayTasks(planDate).last.item.todoTaskId, source);
    expect(repo.todayTasks('2026-12-12').single.title, 'Existing plan');
  });

  testWidgets(
    'the narrow Add dialog scrolls all eligible tasks without search',
    (tester) async {
      tester.view.physicalSize = const Size(320, 620);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime(2027, 1, 1);
      final repo = LocalStudyRepository(
        StudyDatabase(sqlite3.openInMemory()),
        clock: () => now,
      );
      addTearDown(repo.close);
      final study = StudyController(repo, clock: () => now, watchClock: false);
      final firstTopic = repo.addTodoTopic('Research');
      final secondTopic = repo.addTodoTopic('Personal');
      final first = repo.addTodoTask(firstTopic, 'Read');
      final duplicate = repo.addTodoTask(secondTopic, 'Read');
      final emptyTopic = repo.addTodoTopic('Empty topic');
      final unavailable = repo.addTodoTask(emptyTopic, 'Already completed');
      repo.completeTodoTask(unavailable);
      for (var i = 0; i < 50; i++) {
        repo.addTodoTask(secondTopic, 'Task ${i + 1}');
      }
      final last = repo.todoTasks(secondTopic).last.id;
      await launch(tester, study);
      await selectTab(tester, StudyTab.today);
      await tap(tester, find.byTooltip('Previous day'));
      expect(find.text('Thursday, 31 December 2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, addToToday);
      expect(find.text('Add from To-Do List'), findsNothing);
      expect(field('Search tasks'), findsNothing);
      final firstHeading = key('today-topic-$firstTopic');
      final secondHeading = key('today-topic-$secondTopic');
      final firstTask = key('today-select-$first');
      final secondTask = key('today-select-$duplicate');
      expect(
        tester.getTopLeft(firstHeading).dy,
        lessThan(tester.getTopLeft(firstTask).dy),
      );
      expect(
        tester.getTopLeft(firstTask).dy,
        lessThan(tester.getTopLeft(secondHeading).dy),
      );
      expect(
        tester.getTopLeft(secondHeading).dy,
        lessThan(tester.getTopLeft(secondTask).dy),
      );
      expect(find.text('Read'), findsNWidgets(2));
      expect(key('today-topic-$emptyTopic'), findsNothing);
      await tap(tester, key('today-select-$first'));
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.byType(Divider)),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        key('today-select-$last'),
        240,
        scrollable: find.descendant(
          of: dialog,
          matching: find.byType(Scrollable),
        ),
      );
      await tap(tester, key('today-select-$last'));
      await tap(tester, addSelection);
      expect(
        repo.todayTasks('2026-12-31').map((task) => task.item.todoTaskId),
        [first, last],
      );
      expect(repo.todayTasks(study.todayDate), isEmpty);
      expect(firstHeading, findsNothing);
      expect(secondHeading, findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('a long Today list scrolls to its only Add button', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 12);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    for (var index = 0; index < 60; index++) {
      repo.addTodayTask(study.todayDate, 'Planned task ${index + 1}');
    }
    await launch(tester, study);
    await selectTab(tester, StudyTab.today);
    expect(addToToday, findsNothing);
    await tester.scrollUntilVisible(
      addToToday,
      260,
      scrollable: find.descendant(
        of: find.byType(TodayScreen),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(addToToday, findsOneWidget);
    expect(
      tester.getTopLeft(addToToday).dy,
      greaterThan(tester.getBottomLeft(find.text('Planned task 60')).dy),
    );
    await tap(tester, addToToday);
    expect(find.text('New daily task'), findsOneWidget);
  });

  testWidgets('Today selection aligns its title, date, action and topics', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 12);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    const topics = ['Research', 'Statistics'];
    for (final topic in topics) {
      repo.addTodoTask(repo.addTodoTopic(topic), 'Read for $topic');
    }

    await launch(tester, study);
    await selectTab(tester, StudyTab.today);
    await tap(tester, find.byTooltip('Previous day'));
    await tap(tester, addToToday);

    final dialog = find.byType(AlertDialog);
    final title = find.text('Add to Today');
    final date = find.descendant(
      of: dialog,
      matching: find.text('Friday, 11 December'),
    );
    final action = find.text('New daily task');
    final button = find.widgetWithText(TextButton, 'New daily task');
    final left = tester.getTopLeft(title).dx;
    for (final label in [date, action, ...topics.map(find.text)]) {
      expect(tester.getTopLeft(label).dx, closeTo(left, 0.01));
    }
    final firstTopic = find.text(topics.first);
    expect(
      tester.getTopLeft(button).dy,
      greaterThan(tester.getRect(date).bottom),
    );
    expect(
      tester.getTopLeft(firstTopic).dy,
      greaterThan(tester.getRect(button).bottom),
    );
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    expect(tester.widget<Text>(action).style!.fontWeight, FontWeight.bold);
    expect(find.text('New standalone task'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    expect(tester.widget<FilledButton>(addSelection).onPressed, isNull);
  });

  testWidgets('daily task input keeps its date gap in all focus states', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 12);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    await launch(tester, study);
    await selectTab(tester, StudyTab.today);
    await tap(tester, find.byTooltip('Previous day'));
    await tap(tester, addToToday);
    await tap(tester, find.widgetWithText(TextButton, 'New daily task'));

    final dialog = find.byType(AlertDialog);
    final date = find.descendant(
      of: dialog,
      matching: find.text('Friday, 11 December'),
    );
    final input = field('Task name');
    final editor = find.byType(EditableText);
    FocusNode focus() => tester.widget<EditableText>(editor).focusNode;
    void expectDateGap() {
      final dateBottom = tester.getRect(date).bottom;
      expect(tester.getTopLeft(input).dy - dateBottom, closeTo(16, 0.01));
      expect(
        tester.getTopLeft(find.text('Task name')).dy,
        greaterThan(dateBottom),
      );
    }

    expect(find.text('New daily task'), findsOneWidget);
    expect(
      (tester.widget<AlertDialog>(dialog).title as Text).data,
      'New daily task',
    );
    expect(find.widgetWithText(TextButton, 'New daily task'), findsNothing);
    expect(find.text('New standalone task'), findsNothing);
    expect(focus().hasFocus, isTrue);
    expect(tester.widget<EditableText>(editor).controller.text, isEmpty);
    expectDateGap();

    focus().unfocus();
    await tester.pumpAndSettle();
    expect(focus().hasFocus, isFalse);
    expectDateGap();

    await enter(tester, 'Task name', 'Past draft');
    expect(focus().hasFocus, isTrue);
    expectDateGap();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(repo.todayTasks('2026-12-11').single.title, 'Past draft');

    await tap(tester, find.text('Past draft'));
    expectDateGap();
    await tap(tester, input);
    expectDateGap();
    await tap(tester, find.text('Cancel'));

    await tap(tester, key('today-reset'));
    await tap(tester, addToToday);
    await tap(tester, find.widgetWithText(TextButton, 'New daily task'));
    final content = find.descendant(
      of: dialog,
      matching: find.byType(ListView),
    );
    expect(date, findsNothing);
    expect(tester.getTopLeft(input).dy, tester.getTopLeft(content).dy);
    await enter(tester, 'Task name', 'Current draft');
    await tap(tester, addSelection);
    expect(repo.todayTasks(study.todayDate).single.title, 'Current draft');
  });

  testWidgets('a changed remote completion invalidates presentation grace', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 10, 9);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.openInMemory()),
      clock: () => now,
    );
    addTearDown(repo.close);
    final study = StudyController(repo, clock: () => now, watchClock: false);
    addTearDown(study.dispose);
    final topic = repo.addTodoTopic('Research');
    final id = repo.addTodoTask(topic, 'Remote edit');
    study.setTodoCompleted(repo.todoTask(id)!, true);
    expect(study.isInCompletionGrace(repo.todoTask(id)!), isTrue);
    now = DateTime(2026, 12, 10, 9, 1);
    repo.restoreTodoTask(id);
    repo.completeTodoTask(id);
    study.refresh();
    final changed = repo.todoTask(id)!;
    expect(study.isInCompletionGrace(changed), isFalse);
    await tester.pump(const Duration(seconds: 6));
    expect(repo.todoTask(id)!.completedAt, changed.completedAt);
  });
}
