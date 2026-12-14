import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:trackstudy/application/study_controller.dart';
import 'package:trackstudy/data/database.dart';
import 'package:trackstudy/data/local_repository.dart';
import 'package:trackstudy/domain/planning.dart';

import '../test/support/navigation.dart';
import '../test/today_widget_test.dart' as workflow;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native Today workflow, themes and reopen', (tester) async {
    final temporary = Platform.isAndroid
        ? await getTemporaryDirectory()
        : Directory.systemTemp;
    final directory = temporary.createTempSync('trackstudy-today-');
    final path = '${directory.path}/study.sqlite';
    final now = DateTime(2026, 12, 10, 9);
    LocalStudyRepository open() => LocalStudyRepository(
      StudyDatabase(sqlite3.open(path)),
      clock: () => now,
    );
    StudyController controller(LocalStudyRepository repo) =>
        StudyController(repo, clock: () => now, watchClock: false);
    final frame = GlobalKey();
    var repo = open();
    try {
      final study = controller(repo);
      await workflow.launch(tester, study, capture: frame);
      await tester.pumpAndSettle();
      await workflow.exerciseToday(
        tester,
        study,
        live: true,
        capture: (mode) async {
          final boundary =
              frame.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          try {
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            binding.reportData ??= {};
            binding.reportData!['today_${Platform.operatingSystem}_$mode'] =
                base64Encode(
                  png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
                );
          } finally {
            image.dispose();
          }
        },
      );

      repo.close();
      repo = open();
      final reopened = controller(repo);
      await workflow.launch(tester, reopened);
      await tester.pumpAndSettle();
      await selectTab(tester, StudyTab.today);
      expect(
        repo.todayTasks(reopened.todayDate).single.title,
        startsWith('Buy groceries'),
      );
      expect(find.textContaining('Buy groceries'), findsOneWidget);
      await workflow.tap(tester, find.byTooltip('Next day'));
      expect(find.text('Friday, 11 December'), findsOneWidget);
      expect(find.textContaining('Buy groceries'), findsNothing);
      await workflow.tap(tester, workflow.key('today-reset'));
      expect(find.textContaining('Buy groceries'), findsOneWidget);
      final topic = repo.todoTopics().single;
      expect(repo.todoTasks(topic.id).single.completed, isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox());
      repo.close();
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('native Today drag and injected midnight', (tester) async {
    final temporary = Platform.isAndroid
        ? await getTemporaryDirectory()
        : Directory.systemTemp;
    final directory = temporary.createTempSync('trackstudy-rollover-');
    final path = '${directory.path}/study.sqlite';
    var now = DateTime(2028, 2, 28, 23, 59);
    final repo = LocalStudyRepository(
      StudyDatabase(sqlite3.open(path)),
      clock: () => now,
    );
    final study = StudyController(repo, clock: () => now, watchClock: false);
    try {
      await workflow.launch(tester, study);
      await workflow.exerciseTodayReorder(
        tester,
        study,
        android: Platform.isAndroid,
      );
      now = DateTime(2028, 2, 29);
      study.checkClock();
      await tester.pumpAndSettle();
      final items = repo.todayTasks(study.todayDate);
      expect(items.map((item) => item.title), [
        'First reorder task',
        'Third reorder task',
      ]);
      expect(items.every((item) => item.item.startMinute == null), isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox());
      repo.close();
      directory.deleteSync(recursive: true);
    }
  });
}
