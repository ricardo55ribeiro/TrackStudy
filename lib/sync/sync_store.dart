import 'dart:convert';
import '../data/database.dart';
import '../data/category_lifecycle.dart';
import '../domain/models.dart';
import '../domain/week.dart';
import '../domain/planning.dart';
import '../domain/today.dart';
import 'sync_gateway.dart';
import 'sync_history.dart';
import 'today_sync.dart';

/// Durable replication metadata is separate from user-visible domain tables.
class SyncStore {
  final StudyDatabase database;
  SyncStore(this.database);
  String meta(String key) {
    final rows = database.handle.select(
      'SELECT value FROM sync_meta WHERE key=?',
      [key],
    );
    return rows.isEmpty ? '' : rows.first['value'] as String;
  }

  void setMeta(String key, String value) => database.handle.execute(
    'INSERT INTO sync_meta VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',
    [key, value],
  );
  int get pending =>
      database.handle
              .select('SELECT count(*) n FROM sync_records WHERE dirty=1')
              .first['n']
          as int;
  int get conflicts =>
      database.handle
              .select(
                'SELECT count(*) n FROM sync_conflicts WHERE archived_at IS NULL',
              )
              .first['n']
          as int;
  int get savedCopies =>
      database.handle.select('SELECT count(*) n FROM sync_conflicts').first['n']
          as int;
  String exportConflicts() => const JsonEncoder.withIndent('  ').convert(
    database.handle
        .select('SELECT * FROM sync_conflicts')
        .map((r) => Map<String, dynamic>.from(r))
        .toList(),
  );

  List<SyncRow> get activeEntryCopies => database.handle
      .select(
        "SELECT * FROM sync_conflicts WHERE table_name='entries' AND archived_at IS NULL",
      )
      .map((r) => Map<String, dynamic>.from(r))
      .toList();

  SyncRow? entryForArchival(SyncRow copy) {
    final rows = database.handle.select(
      '''SELECT e.*,s.version sync_version,s.writer sync_writer,s.history sync_history
      FROM entries e JOIN sync_records s ON s.record_id=e.id AND s.table_name='entries'
      WHERE e.id=? AND s.dirty=0''',
      [copy['record_id']],
    );
    if (rows.isEmpty) return null;
    final entry = _wire('entries', Map<String, dynamic>.from(rows.first));
    final old = jsonDecode(copy['payload'] as String) as SyncRow;
    if (entry['sync_writer'] != meta('device') ||
        copy['writer'] != entry['sync_writer'] ||
        (copy['version'] as int) > (entry['sync_version'] as int) ||
        old['goal_id'] != entry['goal_id'] ||
        old['amount'] != entry['amount'] ||
        old['source'] != entry['source']) {
      return null;
    }
    return entry;
  }

  bool archiveEntryCopy(SyncRow copy, SyncRow verifiedEntry) {
    final current = entryForArchival(copy);
    if (current == null ||
        !sameSyncContent(current, verifiedEntry) ||
        current['sync_version'] != verifiedEntry['sync_version'] ||
        current['sync_writer'] != verifiedEntry['sync_writer']) {
      return false;
    }
    database.handle.execute(
      '''UPDATE sync_conflicts SET archived_at=?
      WHERE table_name='entries' AND record_id=? AND version=? AND writer=?''',
      [
        DateTime.now().toUtc().toIso8601String(),
        copy['record_id'],
        copy['version'],
        copy['writer'],
      ],
    );
    return true;
  }

  void checkBinding(String account, String project) {
    final owner = meta('account');
    final boundProject = meta('project');
    if ((owner.isNotEmpty && owner != account) ||
        (boundProject.isNotEmpty && boundProject != project)) {
      throw const FormatException(
        'This local dataset belongs to another account or project. Sign in with the original account.',
      );
    }
  }

  void bind(String account, String project, {void Function()? guard}) {
    database.transaction(() {
      guard?.call();
      checkBinding(account, project);
      setMeta('account', account);
      setMeta('project', project);
    });
  }

  List<SyncRow> pendingRows(String table) {
    if (!syncTables.contains(table)) throw ArgumentError('Invalid sync table');
    return database.handle
        .select(
          '''SELECT t.*,s.version sync_version,s.writer sync_writer,s.history sync_history
      FROM $table t JOIN sync_records s ON s.record_id=t.id AND s.table_name=? WHERE s.dirty=1 ORDER BY s.version,t.id''',
          [table],
        )
        .map((r) => _wire(table, Map<String, dynamic>.from(r)))
        .toList();
  }

  SyncRow _wire(String table, SyncRow row) {
    if (table == 'categories') row['active'] = row['active'] == 1;
    if (table == 'category_states') {
      row['included'] = row['included'] == 1;
      row['is_baseline'] = row['is_baseline'] == 1;
    }
    for (final field in [
      'experiment',
      'content',
      'sync_history',
      'today_decisions',
      'field_versions',
      'decision',
    ]) {
      if (row[field] is String) row[field] = jsonDecode(row[field] as String);
    }
    if (table == 'today_items') {
      row['manual'] = row['manual'] == 1;
      row['carry_enabled'] = row['carry_enabled'] == 1;
    }
    return row;
  }

  int _compare(SyncRow a, SyncRow b) {
    final version = (a['sync_version'] as int).compareTo(
      b['sync_version'] as int,
    );
    return version != 0
        ? version
        : (a['sync_writer'] as String).compareTo(b['sync_writer'] as String);
  }

  void _saveConflict(String table, SyncRow row) {
    database.handle.execute(
      'INSERT OR IGNORE INTO sync_conflicts (table_name,record_id,version,writer,payload,saved_at) VALUES (?,?,?,?,?,?)',
      [
        table,
        row['id'],
        row['sync_version'],
        row['sync_writer'],
        jsonEncode(row),
        DateTime.now().toUtc().toIso8601String(),
      ],
    );
  }

  void apply(
    Map<String, List<SyncRow>> remote,
    String account, {
    bool bootstrap = false,
    void Function()? guard,
    bool markInitialSync = false,
    bool fullPull = false,
  }) {
    database.transaction(() {
      guard?.call();
      setMeta('applying', '1');
      // Upgraded databases are never considered pristine. Only untouched,
      // automatically generated defaults on a new device can be adopted away.
      if (bootstrap &&
          meta('pristine_seed') == '1' &&
          (remote['categories']?.isNotEmpty ?? false)) {
        for (final table in [
          'entries',
          'journal',
          'reviews',
          'schedule_blocks',
          'academic_events',
          'todo_topics',
          'todo_tasks',
          'today_items',
        ]) {
          if (database.handle
              .select('SELECT id FROM $table LIMIT 1')
              .isNotEmpty) {
            throw StateError('Pristine seed unexpectedly contains user data');
          }
        }
        database.handle.execute(
          'DELETE FROM weekly_goals; DELETE FROM category_states; DELETE FROM categories; DELETE FROM sync_records;',
        );
      }
      final restoreOmissions = <String>[];
      final restoredTodo = <String, (Object?, Map<String, TodayDecision>)>{};
      final restoredStandalone = <String, TodayDecision>{};
      final replaceToday = fullPull && meta('today_restore_pending') == '1';
      for (final table in syncTables) {
        for (final row in remote[table] ?? <SyncRow>[]) {
          if (replaceToday && table == 'todo_tasks') {
            final id = row['id'] as String;
            final local = database.handle.select(
              'SELECT completed_at,today_decisions FROM todo_tasks WHERE id=? AND deleted_at IS NULL',
              [id],
            ).firstOrNull;
            if (local != null) {
              restoredTodo[id] = (
                local['completed_at'],
                TodayDecision.log(local['today_decisions']),
              );
            }
          }
          if (replaceToday &&
              table == 'today_items' &&
              row['todo_task_id'] == null) {
            final id = row['id'] as String;
            final local = database.handle.select(
              'SELECT decision,plan_date FROM today_items WHERE id=? AND removed_at IS NULL',
              [id],
            ).firstOrNull;
            if (local?['decision'] case final decision?) {
              restoredStandalone[id] = TodayDecision.parse(
                decision,
                local!['plan_date'] as String,
              );
            }
          }
          if (replaceToday &&
              table == 'today_items' &&
              row['removed_at'] == null &&
              database.handle
                  .select(
                    '''
SELECT id FROM today_items WHERE id=? OR (plan_date=? AND todo_task_id=?)
''',
                    [row['id'], row['plan_date'], row['todo_task_id']],
                  )
                  .isEmpty) {
            restoreOmissions.add(row['id'] as String);
          }
          _applyRow(table, row, account);
        }
      }
      normalizeCategoryStatuses(database.handle);
      setMeta('pristine_seed', '0');
      setMeta('applying', '0');
      if (replaceToday) {
        final stamp = DateTime.now().toUtc().toIso8601String();
        _replaceTodayDecisions(restoredTodo, restoredStandalone, stamp);
        for (final id in restoreOmissions) {
          database.handle.execute(
            r'''
UPDATE today_items SET removed_at=?,updated_at=?,
 field_versions=json_set(field_versions,'$.membership',json_array(
    (SELECT CAST(value AS INTEGER)+1 FROM sync_meta WHERE key='clock'),
    (SELECT value FROM sync_meta WHERE key='device')))
WHERE id=?
''',
            [stamp, stamp, id],
          );
        }
        setMeta('today_restore_pending', '0');
      }
      // Include children created offline after another device deleted the topic
      database.handle.execute('''
UPDATE todo_tasks SET
 deleted_at=(SELECT deleted_at FROM todo_topics WHERE id=topic_id),
 updated_at=(SELECT deleted_at FROM todo_topics WHERE id=topic_id)
WHERE deleted_at IS NULL AND topic_id IN (SELECT id FROM todo_topics WHERE deleted_at IS NOT NULL)
''');
      guard?.call();
      if (markInitialSync) setMeta('initial_sync', 'yes');
    });
  }

  void _replaceTodayDecisions(
    Map<String, (Object?, Map<String, TodayDecision>)> todo,
    Map<String, TodayDecision> standalone,
    String stamp,
  ) {
    final db = database.handle;
    final day = LocalDate.key(DateTime.parse(stamp).toLocal());
    List<Object> version() => [int.parse(meta('clock')) + 1, meta('device')];
    bool matches(TodayDecision? a, TodayDecision? b) =>
        a?.completed == b?.completed &&
        a?.editedDate == b?.editedDate &&
        a?.stamp == b?.stamp;
    for (final entry in todo.entries) {
      final local = db.select(
        'SELECT completed_at,today_decisions FROM todo_tasks WHERE id=? AND deleted_at IS NULL',
        [entry.key],
      ).firstOrNull;
      if (local == null) continue;
      final (completedAt, restored) = entry.value;
      final observed = TodayDecision.log(local['today_decisions']);
      final keys = {...observed.keys, ...restored.keys};
      if (local['completed_at'] == completedAt &&
          keys.every((key) => matches(observed[key], restored[key]))) {
        continue;
      }
      final next = version();
      db.execute(
        'UPDATE todo_tasks SET completed_at=?,today_decisions=?,updated_at=? WHERE id=?',
        [
          completedAt,
          jsonEncode({
            for (final key in keys)
              key: [
                ...next,
                ...(restored[key]?.toJson().skip(2) ??
                    [key.compareTo(day) > 0 ? key : day, stamp, null]),
              ],
          }),
          stamp,
          entry.key,
        ],
      );
    }
    for (final entry in standalone.entries) {
      final row = db.select(
        'SELECT decision,plan_date FROM today_items WHERE id=? AND removed_at IS NULL',
        [entry.key],
      ).firstOrNull;
      if (row == null) continue;
      final prior = row['decision'];
      if (prior != null &&
          matches(
            TodayDecision.parse(prior, row['plan_date'] as String),
            entry.value,
          )) {
        continue;
      }
      db.execute('UPDATE today_items SET decision=?,updated_at=? WHERE id=?', [
        jsonEncode([...version(), ...entry.value.toJson().skip(2)]),
        stamp,
        entry.key,
      ]);
    }
  }

  void _applyRow(String table, SyncRow remote, String account) {
    if (table == 'schedule_blocks' || table == 'academic_events') {
      ScheduleColour.parse(remote['colour']);
    }
    if (remote['user_id'] != account) {
      throw StateError('Cloud record has unexpected ownership');
    }
    if (table == 'today_items') {
      const fields = [
        'todo_task_id',
        'text',
        'start_minute',
        'end_minute',
        'completed_at',
        'removed_at',
      ];
      if (!fields.every(remote.containsKey)) {
        throw const FormatException('Incomplete cloud Today record.');
      }
      TodayItem.fromMap(remote).validate();
      remote = {
        'lineage': null,
        'legacy_completed_at': null,
        'decision': null,
        'manual': true,
        'carry_enabled': false,
        'field_versions': <String, Object>{},
        ...remote,
      };
    }
    if (table == 'todo_tasks') {
      remote = {'today_decisions': <String, Object>{}, ...remote};
      TodayDecision.log(remote['today_decisions']);
    }
    final version = remote['sync_version'] as int;
    final remoteHistory = historyOf(remote);
    var mergedHistory = remoteHistory;
    if (version < 0 || version > 9007199254740991) {
      throw const FormatException('Invalid cloud version');
    }
    final clock = int.parse(meta('clock'));
    final observed = remoteHistory.values.fold(
      version,
      (a, b) => a > b ? a : b,
    );
    if (observed > clock) setMeta('clock', '$observed');
    final id = remote['id'] as String;
    // Reconcile concurrent creations of the same natural-key snapshot/review.
    // Ledger entry UUIDs are never changed or duplicated.
    final naturalKey = switch (table) {
      'weekly_goals' || 'category_states' => ['week_start', 'category_id'],
      'reviews' => ['week_start'],
      'today_items' when remote['todo_task_id'] != null => [
        'plan_date',
        'todo_task_id',
      ],
      _ => <String>[],
    };
    if (naturalKey.isNotEmpty) {
      final matches = database.handle.select(
        'SELECT id FROM $table WHERE ${naturalKey.map((key) => '$key=?').join(' AND ')}',
        [for (final key in naturalKey) remote[key]],
      );
      if (matches.isNotEmpty && matches.first['id'] != id) {
        final oldId = matches.first['id'] as String;
        final old = database.handle.select('SELECT * FROM $table WHERE id=?', [
          oldId,
        ]).first;
        final copy = Map<String, dynamic>.from(old)..['id'] = id;
        database.handle.execute('PRAGMA defer_foreign_keys=ON');
        database.handle.execute('DELETE FROM $table WHERE id=?', [oldId]);
        _upsert(table, copy);
        if (table == 'weekly_goals') {
          database.handle.execute(
            'UPDATE entries SET goal_id=? WHERE goal_id=?',
            [id, oldId],
          );
        }
        database.handle.execute(
          'UPDATE sync_records SET record_id=? WHERE table_name=? AND record_id=?',
          [id, table, oldId],
        );
      }
    }
    final rows = database.handle.select(
      '''SELECT t.*,s.version sync_version,s.writer sync_writer,s.history sync_history,s.dirty
      FROM $table t JOIN sync_records s ON s.record_id=t.id AND s.table_name=? WHERE t.id=?''',
      [table, id],
    );
    var pending = false;
    if (rows.isNotEmpty) {
      final local = _wire(table, Map<String, dynamic>.from(rows.first));
      final localHistory = historyOf(local);
      mergedHistory = mergeHistory(localHistory, remoteHistory);
      final localCovers = coversHistory(localHistory, remoteHistory);
      final remoteCovers = coversHistory(remoteHistory, localHistory);
      final divergent =
          !localCovers && !remoteCovers && !sameSyncContent(local, remote);
      var order = remoteCovers && !localCovers
          ? 1
          : localCovers && !remoteCovers
          ? -1
          : _compare(remote, local);
      if (table.startsWith('todo_') &&
          (local['deleted_at'] != null) != (remote['deleted_at'] != null)) {
        order = remote['deleted_at'] != null ? 1 : -1;
      }
      if (table == 'category_states' &&
          local['is_baseline'] != remote['is_baseline']) {
        order = remote['is_baseline'] == false ? 1 : -1;
      }
      if (table == 'today_items') {
        if (remote['plan_date'] != local['plan_date'] ||
            remote['todo_task_id'] != local['todo_task_id'] ||
            remote['lineage'] != local['lineage']) {
          throw const FormatException('Cloud Today identity changed.');
        }
      }
      if (table == 'today_items' || table == 'todo_tasks') {
        final reconciled = table == 'today_items'
            ? mergeTodayFields(remote, local, order >= 0)
            : mergeTodoDecisions(remote, local, order >= 0);
        pending =
            !sameSyncContent(remote, reconciled) ||
            reconciled['sync_version'] != remote['sync_version'] ||
            reconciled['sync_writer'] != remote['sync_writer'];
        if (divergent && table == 'todo_tasks') {
          _saveConflict(table, order < 0 ? remote : local);
        }
        remote = reconciled;
      } else if (order < 0) {
        if (divergent) _saveConflict(table, remote);
        database.handle.execute(
          'UPDATE sync_records SET history=?,dirty=1 WHERE table_name=? AND record_id=?',
          [jsonEncode(mergedHistory), table, id],
        );
        return;
      }
      if (divergent && table != 'today_items' && table != 'todo_tasks') {
        _saveConflict(table, local);
      }
      if (table == 'weekly_goals' &&
          (local['measurement'] != remote['measurement'] ||
              local['unit'] != remote['unit']) &&
          database.handle.select(
            'SELECT id FROM entries WHERE goal_id=? LIMIT 1',
            [id],
          ).isNotEmpty) {
        throw const FormatException(
          'Sync paused: this week has entries with a different unit on another device. Restore matching units on that device, then retry. Local entries are unchanged.',
        );
      }
    }
    final columns = database.handle
        .select('PRAGMA table_info($table)')
        .map((r) => r['name'] as String);
    final data = <String, dynamic>{
      for (final column in columns) column: remote[column],
    };
    if (table == 'categories') {
      data['active'] = remote['active'] == true ? 1 : 0;
    }
    if (table == 'category_states') {
      for (final field in ['included', 'is_baseline']) {
        if (remote[field] is! bool) {
          throw const FormatException('Invalid cloud bar inclusion state');
        }
        data[field] = remote[field] == true ? 1 : 0;
      }
      if (remote['changed_at'] is! String) {
        throw const FormatException('Invalid cloud bar state timestamp');
      }
    }
    if (table == 'categories' || table == 'weekly_goals') {
      GoalConfig.fromMap(data).validate();
    }
    if (data.containsKey('week_start')) {
      Week.parse(data['week_start'] as String);
    }
    if (table == 'reviews') {
      final review = WeeklyReview.fromMap(
        data['week_start'] as String,
        Map<String, dynamic>.from(data['content'] as Map),
      );
      if (review.wins.length != 3 || review.done.length != 3) {
        throw const FormatException('Invalid cloud review');
      }
    }
    if (table == 'journal') Map<String, String>.from(data['experiment'] as Map);
    if (table == 'schedule_blocks') ScheduleBlock.fromMap(data).validate();
    if (table == 'academic_events') AcademicEvent.fromMap(data).validate();
    for (final field in [
      'experiment',
      'content',
      'today_decisions',
      'field_versions',
      'decision',
    ]) {
      if (data[field] != null) data[field] = jsonEncode(data[field]);
    }
    for (final flag in ['manual', 'carry_enabled']) {
      if (data.containsKey(flag)) data[flag] = data[flag] == true ? 1 : 0;
    }
    for (final field in [
      'created_at',
      'updated_at',
      'archived_at',
      'undone_at',
      'deleted_at',
      'answered_at',
      'completed_at',
      'removed_at',
      'legacy_completed_at',
      'changed_at',
    ]) {
      if (data[field] != null) {
        data[field] = DateTime.parse(
          data[field] as String,
        ).toUtc().toIso8601String();
      }
    }
    _upsert(table, data);
    database.handle.execute(
      '''INSERT INTO sync_records (table_name,record_id,version,writer,dirty,history) VALUES (?,?,?,?,?,?)
      ON CONFLICT(table_name,record_id) DO UPDATE SET version=excluded.version,writer=excluded.writer,dirty=excluded.dirty,history=excluded.history''',
      [
        table,
        id,
        remote['sync_version'],
        remote['sync_writer'],
        !pending && coversHistory(remoteHistory, mergedHistory) ? 0 : 1,
        jsonEncode(mergedHistory),
      ],
    );
  }

  void _upsert(String table, SyncRow data) {
    database.handle.execute(
      '''INSERT INTO $table (${data.keys.join(',')}) VALUES (${List.filled(data.length, '?').join(',')})
      ON CONFLICT(id) DO UPDATE SET ${data.keys.where((k) => k != 'id').map((k) => '$k=excluded.$k').join(',')}''',
      data.values.toList(),
    );
  }
}
