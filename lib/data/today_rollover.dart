import '../domain/planning.dart';
import '../domain/today.dart';
import '../domain/todo.dart';
import 'database.dart';

class TodayRollover {
  final StudyDatabase database;
  final DateTime Function() clock;
  TodayRollover(this.database, this.clock);

  List<TodayTask> tasks(String date) {
    LocalDate.parse(date);
    final actual = LocalDate.key(clock());
    final db = database.handle;
    final rows = db.select(
      '''
SELECT i.*, t.text source_text, t.topic_id source_topic, t.position source_position,
       t.created_at source_created, t.updated_at source_updated, t.completed_at source_completed,
       t.today_decisions source_decisions
FROM today_items i LEFT JOIN todo_tasks t ON i.todo_task_id=t.id
LEFT JOIN todo_topics p ON p.id=t.topic_id
WHERE i.plan_date=? AND i.removed_at IS NULL
  AND (i.todo_task_id IS NULL OR (p.id IS NOT NULL AND t.deleted_at IS NULL AND p.deleted_at IS NULL))
ORDER BY i.position,i.manual DESC,i.id
''',
      [date],
    );
    return [for (final row in rows) ?_task(row, date, actual)];
  }

  TodayTask? _task(Map<String, Object?> row, String date, String actual) {
    final item = TodayItem.fromMap(row);
    final future = date.compareTo(actual) > 0;
    if (future && !item.manual) return null;
    final source = item.todoTaskId == null
        ? null
        : TodoTask(
            id: item.todoTaskId!,
            topicId: row['source_topic'] as String,
            text: row['source_text'] as String,
            position: row['source_position'] as int,
            createdAt: row['source_created'] as String,
            updatedAt: row['source_updated'] as String,
            completedAt: row['source_completed'] as String?,
          );
    final chain = _chain(item);
    final log = _decisions(chain, row['source_decisions']);
    if (!item.manual && _stale(chain, log)) return null;
    if (future) return TodayTask(item, source);
    final decision = _latest(log, (day, action) {
      if (day == date) return true;
      return day.compareTo(date) < 0 &&
          (action.editedDate.compareTo(date) >= 0 || item.manual);
    });
    final stamp = decision == null
        ? item.legacyCompletedAt ?? item.completedAt
        : decision.completed == true
        ? decision.stamp
        : null;
    return TodayTask(item, source, completedAt: stamp);
  }

  List<TodayItem> _chain(TodayItem item) => database.handle
      .select(
        '''
SELECT * FROM today_items WHERE COALESCE(todo_task_id,lineage,id)=?
 AND plan_date<=? ORDER BY plan_date
''',
        [item.logicalId, item.planDate],
      )
      .map(TodayItem.fromMap)
      .toList();

  Map<String, TodayDecision> _decisions(
    List<TodayItem> chain,
    Object? linkedLog,
  ) => linkedLog == null
      ? {for (final item in chain) item.planDate: ?item.decision}
      : TodayDecision.log(linkedLog);

  TodayDecision? _latest(
    Map<String, TodayDecision> log,
    bool Function(String, TodayDecision) include,
  ) {
    String? latest;
    for (final day in log.keys) {
      if (log[day]!.completed != null &&
          include(day, log[day]!) &&
          (latest == null || day.compareTo(latest) > 0)) {
        latest = day;
      }
    }
    return latest == null ? null : log[latest];
  }

  bool _stale(List<TodayItem> chain, Map<String, TodayDecision> log) {
    for (var index = chain.length - 1; index >= 0; index--) {
      final item = chain[index];
      if (item.manual) return false;
      final before = _latest(
        log,
        (day, action) =>
            day.compareTo(item.planDate) < 0 &&
            action.editedDate.compareTo(item.planDate) < 0,
      );
      if (before?.completed ?? false) return true;
      if (index == 0) continue;
      final previous = chain[index - 1];
      if (previous.removedAt case final removal?) {
        final removedDate = LocalDate.key(DateTime.parse(removal).toLocal());
        if (removedDate.compareTo(item.planDate) < 0) return true;
      }
    }
    return false;
  }

  /// Complete up to one batch and return a cursor if another batch may remain
  String? reconcile({String after = ''}) {
    final actual = LocalDate.key(clock());
    final db = database.handle;
    if (after.isEmpty) {
      database.transaction(() {
        db.execute(
          "INSERT OR IGNORE INTO sync_meta VALUES ('today_activation',?)",
          [actual],
        );
        db.execute('''
UPDATE today_items SET carry_enabled=1
 WHERE carry_enabled=0 AND removed_at IS NULL
 AND plan_date>=(SELECT value FROM sync_meta WHERE key='today_activation')
''');
      });
    }
    for (var batch = 0; batch < 12; batch++) {
      final missing = db.select(
        '''
SELECT i.plan_date FROM today_items i
WHERE i.carry_enabled=1 AND i.removed_at IS NULL AND i.plan_date>? AND i.plan_date<?
 AND NOT EXISTS (
   SELECT 1 FROM today_items n WHERE n.plan_date=date(i.plan_date,'+1 day')
    AND COALESCE(n.todo_task_id,n.lineage,n.id)=COALESCE(i.todo_task_id,i.lineage,i.id)
 )
ORDER BY i.plan_date LIMIT 1
''',
        [after, actual],
      );
      if (missing.isEmpty) return null;
      after = missing.single['plan_date'] as String;
      database.transaction(() => _carry(after, nextPlanDate(after)));
    }
    return after;
  }

  void _carry(String from, String to) {
    final db = database.handle;
    var position =
        db.select(
              'SELECT COALESCE(MAX(position),-1)+1 n FROM today_items WHERE plan_date=?',
              [to],
            ).single['n']
            as int;
    for (final task in tasks(from)) {
      final item = task.item;
      if (!item.carryEnabled || task.completed) continue;
      final chain = _chain(item);
      if (_broken(chain)) continue;
      if (item.todoTaskId case final source?) {
        final log = TodayDecision.log(
          db.select('SELECT today_decisions FROM todo_tasks WHERE id=?', [
            source,
          ]).single['today_decisions'],
        );
        if (log[to]?.completed ?? false) continue;
      }
      final stamp = clock().toUtc().toIso8601String();
      db.execute(
        '''
INSERT INTO today_items (id,plan_date,todo_task_id,lineage,text,position,colour,created_at,updated_at,manual,carry_enabled)
VALUES (?,?,?,?,?,?,?,?,?,0,1) ON CONFLICT DO NOTHING
''',
        [
          todayOccurrenceId(item.logicalId, to),
          to,
          item.todoTaskId,
          item.todoTaskId == null ? item.logicalId : null,
          item.text,
          position,
          item.colour.name,
          stamp,
          stamp,
        ],
      );
      if (db.updatedRows != 0) position++;
    }
  }

  bool _broken(List<TodayItem> chain) {
    for (final item in chain.reversed) {
      if (item.removedAt != null) return true;
      if (item.manual) return false;
    }
    return false;
  }
}
