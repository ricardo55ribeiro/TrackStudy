import 'models.dart';
import 'week.dart';
import 'planning.dart';
import 'todo.dart';
import 'today.dart';

abstract interface class StudyRepository {
  String get location;
  List<Category> categories();
  List<WeeklyProgress> loadWeek(Week week, {required Week current});
  void saveCategory(String? id, GoalConfig config, Week current);
  void setCategoryStatus(
    String id, {
    required Week current,
    required bool active,
    required bool archived,
  });
  void reorder(List<String> ids);
  void commit(String goalId, int amount, Week current);
  void undo(String goalId, Week current);
  List<LedgerEntry> entries(String goalId);
  void setUndone(String entryId, bool undone, Week current);
  List<JournalEntry> journal(String search);
  void saveJournal(JournalEntry entry);
  void answerJournal(String id, String? answer, {required String question});
  WeeklyReview review(Week week);
  void saveReview(WeeklyReview review);
  List<ScheduleBlock> schedule(int weekday);
  void saveSchedule(ScheduleBlock block);
  void deleteSchedule(String id);
  List<AcademicEvent> academicEvents(DateTime month);
  void saveAcademicEvent(AcademicEvent event);
  void deleteAcademicEvent(String id);
  List<TodoTopic> todoTopics();
  List<TodoTask> todoTasks(String topicId);
  TodoTask? todoTask(String id);
  String addTodoTopic(String title);
  void renameTodoTopic(String id, String title);
  void deleteTodoTopic(String id);
  void reorderTodoTopics(List<String> ids);
  String addTodoTask(String topicId, String text);
  void editTodoTask(String id, String text);
  void deleteTodoTask(String id);
  void reorderTodoTasks(String topicId, List<String> ids);
  String? completeTodoTask(String id);
  void restoreTodoTask(String id, {String? undoCompletion});
  List<TodayTask> todayTasks(String date);
  String? reconcileToday({String after = ''});
  void reorderTodayTasks(
    String date,
    List<String> ids, {
    required List<String> expectedOrder,
  });
  int addTodayFromTodo(String date, Iterable<String> ids);
  String addTodayTask(String date, String text);
  void saveTodayTime(
    String id,
    String date,
    int? start,
    int? end,
    ScheduleColour colour, {
    String? text,
  });
  String? setTodayCompleted(
    String id,
    String date,
    bool completed, {
    String? undoTodoCompletion,
  });
  void removeTodayTask(String id, String date);
  String preference(String key, String fallback);
  void setPreference(String key, String value);
  String exportJson();
  void restoreJson(String data);
  void close();
}
