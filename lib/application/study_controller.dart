import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/models.dart';
import '../domain/repository.dart';
import '../domain/week.dart';
import '../domain/planning.dart';
import '../domain/todo.dart';
import '../domain/today.dart';

final repositoryProvider = Provider<StudyRepository>(
  (ref) => throw UnimplementedError('Repository must be supplied at startup'),
);
final studyWriteProvider = Provider<void Function(void Function())?>(
  (ref) => null,
);
final refreshOnResumeProvider = Provider<bool>((ref) => false);
final studyProvider = ChangeNotifierProvider<StudyController>(
  (ref) => StudyController(
    ref.watch(repositoryProvider),
    write: ref.watch(studyWriteProvider),
    refreshOnResume: ref.watch(refreshOnResumeProvider),
  ),
);

class StudyController extends ChangeNotifier with WidgetsBindingObserver {
  final StudyRepository repository;
  final DateTime Function() clock;
  final void Function(void Function())? write;
  final bool refreshOnResume;
  late Week current, selected;
  late String todayDate;
  List<WeeklyProgress> progress = [];
  String? error;
  Timer? _timer;
  final _completionGrace = <String, ({String stamp, Timer timer})>{};
  StudyController(
    this.repository, {
    DateTime Function()? clock,
    bool watchClock = true,
    this.write,
    this.refreshOnResume = false,
  }) : clock = clock ?? DateTime.now {
    final now = this.clock();
    todayDate = LocalDate.key(now);
    current = Week.containing(now);
    selected = current;
    refresh();
    if (watchClock) {
      WidgetsBinding.instance.addObserver(this);
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => checkClock());
    }
  }
  bool get editable => selected == current;
  List<StudyTab> get tabOrder =>
      StudyTabOrder.decode(repository.preference('tab.order', ''));
  void reorderTab(int oldIndex, int newIndex) {
    final tabs = tabOrder.toList();
    if (oldIndex < 0 ||
        oldIndex >= tabs.length ||
        newIndex < 0 ||
        newIndex >= tabs.length) {
      return;
    }
    tabs.insert(newIndex, tabs.removeAt(oldIndex));
    perform(
      () => repository.setPreference(
        'tab.order',
        jsonEncode(tabs.map((tab) => tab.name).toList()),
      ),
    );
  }

  List<StudyTab> get enabledTabs {
    final order = tabOrder;
    final enabled = order
        .where(
          (tab) => repository.preference('tab.${tab.name}', 'true') != 'false',
        )
        .toList();
    // Keep malformed or restored preferences navigable without changing data
    return enabled.isEmpty ? [order.first] : enabled;
  }

  bool tabVisible(StudyTab tab) => enabledTabs.contains(tab);
  bool setTabVisible(StudyTab tab, bool visible) {
    if (!visible && tabVisible(tab) && enabledTabs.length == 1) return false;
    return perform(
      () => repository.setPreference('tab.${tab.name}', '$visible'),
    );
  }

  void reorderCategory(int oldIndex, int newIndex) {
    checkClock();
    if (!editable) return;
    final categories = repository.categories();
    final active = categories
        .where((category) => category.active && !category.archived)
        .toList();
    if (oldIndex < 0 ||
        oldIndex >= active.length ||
        newIndex < 0 ||
        newIndex >= active.length) {
      return;
    }
    active.insert(newIndex, active.removeAt(oldIndex));
    reorderBars(active.map((category) => category.id).toList());
  }

  void reorderBars(List<String> activeIds) {
    checkClock();
    if (!editable) return;
    final categories = repository.categories();
    final active = categories
        .where((c) => c.active && !c.archived)
        .map((c) => c.id)
        .toSet();
    if (activeIds.length != active.length ||
        activeIds.toSet().length != activeIds.length ||
        !active.containsAll(activeIds)) {
      error = 'Bars changed. Try dragging again.';
      notifyListeners();
      return;
    }
    var index = 0;
    // Keep archived slots so restoration retains a sensible existing position
    final ids = [
      for (final category in categories)
        active.contains(category.id) ? activeIds[index++] : category.id,
    ];
    perform(() => repository.reorder(ids));
  }

  void archiveBar(String id, bool archived, Week expectedWeek) {
    checkClock();
    if (!editable || current != expectedWeek) {
      error = 'The selected week changed. Return to this week and try again.';
      notifyListeners();
      return;
    }
    perform(
      () => repository.setCategoryStatus(
        id,
        current: current,
        active: !archived,
        archived: archived,
      ),
    );
  }

  ThemeMode get theme => ThemeMode.values.firstWhere(
    (v) => v.name == repository.preference('theme', 'system'),
    orElse: () => ThemeMode.system,
  );
  void setTheme(ThemeMode value) =>
      perform(() => repository.setPreference('theme', value.name));
  void refresh() {
    try {
      _discardStaleCompletions();
      progress = repository.loadWeek(selected, current: current);
      error = null;
    } catch (e) {
      error = 'Could not load your data. $e';
    }
    notifyListeners();
  }

  bool perform(void Function() operation) {
    try {
      final writer = write;
      if (writer == null) {
        operation();
      } else {
        writer(operation);
      }
      refresh();
      return error == null;
    } catch (e) {
      error = e is FormatException
          ? e.message
          : 'Changes could not be saved. $e';
      notifyListeners();
      return false;
    }
  }

  bool isInCompletionGrace(TodoTask task) =>
      task.completed && _completionGrace[task.id]?.stamp == task.completedAt;

  void _cancelCompletion(String id) =>
      _completionGrace.remove(id)?.timer.cancel();

  void _discardStaleCompletions() {
    for (final id in _completionGrace.keys.toList()) {
      if (repository.todoTask(id)?.completedAt != _completionGrace[id]!.stamp) {
        _cancelCompletion(id);
      }
    }
  }

  bool setTodoCompleted(TodoTask task, bool completed) =>
      perform(() => _setTodoCompleted(task, completed));

  bool setTodayCompleted(
    TodayTask task,
    bool completed, {
    required String expectedDate,
  }) => perform(() {
    final item = task.item;
    requireCurrentDate(expectedDate);
    if (task.source case final source?) {
      if (!repository
          .todayTasks(item.planDate)
          .any((t) => t.item.id == item.id)) {
        throw const FormatException('This Today item is no longer available.');
      }
      _setTodoCompleted(source, completed);
    } else {
      repository.setTodayCompleted(item.id, item.planDate, completed);
    }
  });

  void _setTodoCompleted(TodoTask task, bool completed) {
    final latest = repository.todoTask(task.id);
    if (latest == null || latest.completedAt != task.completedAt) {
      throw const FormatException('This task changed. Try again.');
    }
    if (latest.completed == completed) return;
    if (!completed) {
      repository.restoreTodoTask(
        task.id,
        undoCompletion: isInCompletionGrace(latest) ? latest.completedAt : null,
      );
      _cancelCompletion(task.id);
      return;
    }
    final stamp = repository.completeTodoTask(task.id);
    if (stamp == null) return;
    _cancelCompletion(task.id);
    _completionGrace[task.id] = (
      stamp: stamp,
      timer: Timer(const Duration(seconds: 5), () {
        _completionGrace.remove(task.id);
        notifyListeners();
      }),
    );
  }

  void requireCurrentDate(String expected) {
    checkClock();
    if (expected != todayDate) {
      throw const FormatException('The date changed. Reopen this dialog.');
    }
  }

  void checkClock() {
    final now = clock();
    final date = LocalDate.key(now);
    final dateChanged = date != todayDate;
    todayDate = date;
    final next = Week.containing(now);
    if (next != current) {
      final following = selected == current;
      current = next;
      if (following || selected.compareTo(current) > 0) {
        selected = current;
      }
      refresh();
    } else if (dateChanged) {
      notifyListeners();
    }
  }

  void navigate(Week week) {
    checkClock();
    if (week.compareTo(current) <= 0) {
      selected = week;
      refresh();
    }
  }

  bool add(WeeklyProgress p, String input) {
    checkClock();
    return perform(
      () => repository.commit(
        p.goalId,
        Amount.parse(
          input,
          discrete: p.config.measurement == Measurement.discrete,
        ),
        current,
      ),
    );
  }

  void undo(WeeklyProgress p) {
    checkClock();
    perform(() => repository.undo(p.goalId, current));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      checkClock();
      if (refreshOnResume) refresh();
    }
  }

  @override
  void dispose() {
    for (final id in _completionGrace.keys.toList()) {
      _cancelCompletion(id);
    }
    _timer?.cancel();
    if (_timer != null) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }
}
