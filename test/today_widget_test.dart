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
  expect(find.text('Add tasks for today using +'), findsOneWidget);
  await tap(tester, find.byTooltip('Add to Today'));
  await tap(tester, key('today-select-$source'));
  await tap(tester, find.widgetWithText(FilledButton, 'Add'));
  final linked = repository.todayTasks(date).single.item.id;
  await tap(tester, find.byTooltip('Add to Today'));
  await tap(tester, find.text('New task for today only'));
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
    await tap(tester, find.byTooltip('Add to Today'));
    await tap(tester, find.text('New task for today only'));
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
