import 'package:sqlite3/sqlite3.dart';

class StudyDatabase {
  final Database handle;
  StudyDatabase(this.handle) {
    _configure();
    migrate();
  }

  StudyDatabase._existing(this.handle) {
    if (_schemaVersion != version) {
      throw StateError(
        'The existing database needs to be opened in TrackStudy',
      );
    }
    _configure();
  }

  static StudyDatabase openExisting(String path) {
    final handle = sqlite3.open(path, mode: OpenMode.readWrite);
    try {
      return StudyDatabase._existing(handle);
    } catch (_) {
      handle.close();
      rethrow;
    }
  }

  void _configure() {
    handle.execute('PRAGMA foreign_keys = ON');
    handle.execute('PRAGMA busy_timeout = 5000');
    handle.execute('PRAGMA journal_mode = WAL');
    handle.execute('PRAGMA synchronous = FULL');
  }

  static const version = 13;
  static const _planningColourColumn =
      "colour TEXT NOT NULL DEFAULT 'blue' CHECK(colour IN ('blue','orange','green','red','black','yellow'))";
  int get _schemaVersion =>
      handle.select('PRAGMA user_version').first.values.first as int;
  void transaction(void Function() action) {
    handle.execute('BEGIN IMMEDIATE');
    try {
      action();
      handle.execute('COMMIT');
    } catch (_) {
      handle.execute('ROLLBACK');
      rethrow;
    }
  }

  void migrate() {
    transaction(() {
      final old = _schemaVersion;
      if (old == version) return;
      if (old > version) {
        throw StateError(
          'This database belongs to a newer TrackStudy version. Please upgrade the app.',
        );
      }
      if (old < 1) {
        handle.execute('''
CREATE TABLE categories (
 id TEXT PRIMARY KEY, name TEXT NOT NULL, measurement TEXT NOT NULL CHECK(measurement IN ('continuous','discrete')),
 unit TEXT NOT NULL, floor INTEGER NOT NULL CHECK(floor>=0), target INTEGER NOT NULL CHECK(target>0 AND target>=floor),
 increment INTEGER NOT NULL CHECK(increment>0), step INTEGER NOT NULL CHECK(step>0),
 position INTEGER NOT NULL, active INTEGER NOT NULL CHECK(active IN (0,1)),
 created_at TEXT NOT NULL, updated_at TEXT NOT NULL, archived_at TEXT
);
CREATE TABLE weekly_goals (
 id TEXT PRIMARY KEY, category_id TEXT NOT NULL REFERENCES categories(id), week_start TEXT NOT NULL,
 name TEXT NOT NULL, measurement TEXT NOT NULL CHECK(measurement IN ('continuous','discrete')), unit TEXT NOT NULL,
 floor INTEGER NOT NULL CHECK(floor>=0), target INTEGER NOT NULL CHECK(target>0 AND target>=floor),
 increment INTEGER NOT NULL CHECK(increment>0), step INTEGER NOT NULL CHECK(step>0),
 position INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
 UNIQUE(category_id,week_start)
);
CREATE TABLE entries (
 id TEXT PRIMARY KEY, goal_id TEXT NOT NULL REFERENCES weekly_goals(id),
 amount INTEGER NOT NULL CHECK(typeof(amount)='integer' AND amount>0 AND amount<=100000000),
 created_at TEXT NOT NULL, updated_at TEXT NOT NULL, undone_at TEXT, source TEXT NOT NULL
);
CREATE TABLE journal (
 id TEXT PRIMARY KEY, learned TEXT NOT NULL, question TEXT NOT NULL, next TEXT NOT NULL,
 experiment TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
);
CREATE TABLE reviews (
 id TEXT PRIMARY KEY, week_start TEXT NOT NULL UNIQUE, content TEXT NOT NULL,
 created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
);
CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL);
''');
      }
      if (old < 2) {
        handle.execute('''
CREATE INDEX entries_goal_active ON entries(goal_id,undone_at,created_at);
CREATE INDEX goals_week ON weekly_goals(week_start,position);
CREATE INDEX journal_date ON journal(created_at DESC);
''');
      }
      if (old < 3) {
        handle.execute('''
CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO sync_meta VALUES ('clock','0'),('applying','0'),('device',lower(hex(randomblob(16))));
CREATE TABLE sync_records (
 table_name TEXT NOT NULL, record_id TEXT NOT NULL,
 version INTEGER NOT NULL, writer TEXT NOT NULL, dirty INTEGER NOT NULL,
 PRIMARY KEY(table_name,record_id)
);
CREATE TABLE sync_conflicts (
 table_name TEXT NOT NULL, record_id TEXT NOT NULL, version INTEGER NOT NULL,
 writer TEXT NOT NULL, payload TEXT NOT NULL, saved_at TEXT NOT NULL,
 PRIMARY KEY(table_name,record_id,version,writer)
);
''');
        for (final table in [
          'categories',
          'weekly_goals',
          'entries',
          'journal',
          'reviews',
        ]) {
          handle.execute(
            "INSERT INTO sync_records SELECT '$table',id,1,(SELECT value FROM sync_meta WHERE key='device'),1 FROM $table",
          );
          for (final event in ['INSERT', 'UPDATE']) {
            handle.execute('''
CREATE TRIGGER sync_${table}_${event.toLowerCase()} AFTER $event ON $table
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 UPDATE sync_meta SET value=CAST(value AS INTEGER)+1 WHERE key='clock';
 INSERT INTO sync_records VALUES ('$table',NEW.id,(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock'),(SELECT value FROM sync_meta WHERE key='device'),1)
 ON CONFLICT(table_name,record_id) DO UPDATE SET version=excluded.version,writer=excluded.writer,dirty=1;
 ${table == 'weekly_goals' && event == 'INSERT' ? '' : "UPDATE sync_meta SET value='0' WHERE key='pristine_seed';"}
END;
''');
          }
          handle.execute('''
CREATE TRIGGER sync_${table}_delete AFTER DELETE ON $table
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 DELETE FROM sync_records WHERE table_name='$table' AND record_id=OLD.id;
 UPDATE sync_meta SET value='0' WHERE key='pristine_seed';
END;
''');
        }
        handle.execute("UPDATE sync_meta SET value='1' WHERE key='clock'");
      }
      if (old < 4) {
        handle.execute(
          "ALTER TABLE sync_records ADD COLUMN history TEXT NOT NULL DEFAULT '{}'",
        );
        handle.execute(
          'ALTER TABLE sync_conflicts ADD COLUMN archived_at TEXT',
        );
        for (final table in [
          'categories',
          'weekly_goals',
          'entries',
          'journal',
          'reviews',
        ]) {
          for (final event in ['INSERT', 'UPDATE']) {
            handle.execute('DROP TRIGGER sync_${table}_${event.toLowerCase()}');
            handle.execute('''
CREATE TRIGGER sync_${table}_${event.toLowerCase()} AFTER $event ON $table
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 UPDATE sync_meta SET value=CAST(value AS INTEGER)+1 WHERE key='clock';
 INSERT INTO sync_records (table_name,record_id,version,writer,dirty,history)
 VALUES ('$table',NEW.id,(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock'),(SELECT value FROM sync_meta WHERE key='device'),1,
 json_object((SELECT value FROM sync_meta WHERE key='device'),(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock')))
 ON CONFLICT(table_name,record_id) DO UPDATE SET
 history=json_set(json_set(sync_records.history,'\$.'||json_quote(sync_records.writer),sync_records.version),'\$.'||json_quote(excluded.writer),excluded.version),
 version=excluded.version,writer=excluded.writer,dirty=1;
 ${table == 'weekly_goals' && event == 'INSERT' ? '' : "UPDATE sync_meta SET value='0' WHERE key='pristine_seed';"}
END;
''');
          }
        }
      }
      if (old < 5) {
        handle.execute('''
CREATE TABLE schedule_blocks (
 id TEXT PRIMARY KEY, title TEXT NOT NULL CHECK(length(trim(title)) BETWEEN 1 AND 120),
 weekday INTEGER NOT NULL CHECK(weekday BETWEEN 1 AND 7),
 start_minute INTEGER NOT NULL CHECK(typeof(start_minute)='integer' AND start_minute>=0 AND start_minute<1440),
 end_minute INTEGER NOT NULL CHECK(typeof(end_minute)='integer' AND end_minute>start_minute AND end_minute<=1440),
 created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
);
CREATE INDEX schedule_day ON schedule_blocks(weekday,start_minute);
CREATE TABLE academic_events (
 id TEXT PRIMARY KEY, title TEXT NOT NULL CHECK(length(trim(title)) BETWEEN 1 AND 120),
 event_date TEXT NOT NULL, event_type TEXT NOT NULL CHECK(event_type IN ('exam','test','project','presentation','deadline','other')),
 note TEXT NOT NULL CHECK(length(note)<=2000), created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
);
CREATE INDEX academic_date ON academic_events(event_date);
''');
        for (final table in ['schedule_blocks', 'academic_events']) {
          for (final event in ['INSERT', 'UPDATE']) {
            handle.execute('''
CREATE TRIGGER sync_${table}_${event.toLowerCase()} AFTER $event ON $table
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 UPDATE sync_meta SET value=CAST(value AS INTEGER)+1 WHERE key='clock';
 INSERT INTO sync_records (table_name,record_id,version,writer,dirty,history)
 VALUES ('$table',NEW.id,(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock'),(SELECT value FROM sync_meta WHERE key='device'),1,
 json_object((SELECT value FROM sync_meta WHERE key='device'),(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock')))
 ON CONFLICT(table_name,record_id) DO UPDATE SET
 history=json_set(json_set(sync_records.history,'\$.'||json_quote(sync_records.writer),sync_records.version),'\$.'||json_quote(excluded.writer),excluded.version),
 version=excluded.version,writer=excluded.writer,dirty=1;
 UPDATE sync_meta SET value='0' WHERE key='pristine_seed';
END;
''');
          }
        }
      }
      if (old < 6) {
        handle.execute('''
ALTER TABLE journal ADD COLUMN answer TEXT;
ALTER TABLE journal ADD COLUMN answered_at TEXT;
ALTER TABLE schedule_blocks ADD COLUMN description TEXT CHECK(description IS NULL OR length(description)<=2000);
''');
      }
      if (old < 7) {
        handle.execute('''
CREATE TABLE todo_topics (
 id TEXT PRIMARY KEY, title TEXT NOT NULL CHECK(length(trim(title))>0),
 position INTEGER NOT NULL CHECK(typeof(position)='integer' AND position>=0),
 created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
);
CREATE TABLE todo_tasks (
 id TEXT PRIMARY KEY, topic_id TEXT NOT NULL REFERENCES todo_topics(id),
 text TEXT NOT NULL CHECK(length(trim(text))>0),
 position INTEGER NOT NULL CHECK(typeof(position)='integer' AND position>=0),
 completed_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
);
CREATE INDEX todo_topics_order ON todo_topics(position,id);
CREATE INDEX todo_tasks_order ON todo_tasks(topic_id,position,id);
CREATE INDEX todo_tasks_finished ON todo_tasks(topic_id,completed_at DESC,id);
CREATE TRIGGER todo_task_parent BEFORE UPDATE OF topic_id ON todo_tasks
WHEN NEW.topic_id<>OLD.topic_id
BEGIN SELECT RAISE(ABORT,'A task cannot change topic'); END;
''');
        for (final table in ['todo_topics', 'todo_tasks']) {
          handle.execute('''
CREATE TRIGGER ${table}_keep_deleted BEFORE UPDATE ON $table
WHEN OLD.deleted_at IS NOT NULL AND NEW.deleted_at IS NULL
BEGIN SELECT RAISE(ABORT,'Deleted to-do records cannot be restored with the same ID'); END;
''');
          for (final event in ['INSERT', 'UPDATE']) {
            handle.execute('''
CREATE TRIGGER sync_${table}_${event.toLowerCase()} AFTER $event ON $table
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 UPDATE sync_meta SET value=CAST(value AS INTEGER)+1 WHERE key='clock';
 INSERT INTO sync_records (table_name,record_id,version,writer,dirty,history)
 VALUES ('$table',NEW.id,(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock'),(SELECT value FROM sync_meta WHERE key='device'),1,
 json_object((SELECT value FROM sync_meta WHERE key='device'),(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock')))
 ON CONFLICT(table_name,record_id) DO UPDATE SET
 history=json_set(json_set(sync_records.history,'\$.'||json_quote(sync_records.writer),sync_records.version),'\$.'||json_quote(excluded.writer),excluded.version),
 version=excluded.version,writer=excluded.writer,dirty=1;
 UPDATE sync_meta SET value='0' WHERE key='pristine_seed';
END;
''');
          }
        }
      }
      if (old < 8) {
        handle.execute('''
CREATE TABLE category_states (
 id TEXT PRIMARY KEY, category_id TEXT NOT NULL REFERENCES categories(id),
 week_start TEXT NOT NULL, included INTEGER NOT NULL CHECK(included IN (0,1)),
 is_baseline INTEGER NOT NULL CHECK(is_baseline IN (0,1)),
 changed_at TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
 UNIQUE(category_id,week_start)
);
CREATE INDEX category_states_week ON category_states(category_id,week_start);
CREATE TRIGGER category_state_identity BEFORE UPDATE ON category_states
WHEN NEW.category_id<>OLD.category_id OR NEW.week_start<>OLD.week_start
BEGIN SELECT RAISE(ABORT,'A bar state cannot change category or week'); END;
''');
        for (final event in ['INSERT', 'UPDATE']) {
          handle.execute('''
CREATE TRIGGER sync_category_states_${event.toLowerCase()} AFTER $event ON category_states
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 UPDATE sync_meta SET value=CAST(value AS INTEGER)+1 WHERE key='clock';
 INSERT INTO sync_records (table_name,record_id,version,writer,dirty,history)
 VALUES ('category_states',NEW.id,(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock'),(SELECT value FROM sync_meta WHERE key='device'),1,
 json_object((SELECT value FROM sync_meta WHERE key='device'),(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock')))
 ON CONFLICT(table_name,record_id) DO UPDATE SET
 history=json_set(json_set(sync_records.history,'\$.'||json_quote(sync_records.writer),sync_records.version),'\$.'||json_quote(excluded.writer),excluded.version),
 version=excluded.version,writer=excluded.writer,dirty=1;
 UPDATE sync_meta SET value='0' WHERE key='pristine_seed' AND NEW.is_baseline=0;
END;
''');
        }
        handle.execute('''
CREATE TRIGGER sync_category_states_delete AFTER DELETE ON category_states
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 DELETE FROM sync_records WHERE table_name='category_states' AND record_id=OLD.id;
END;
''');
      }
      if (old < 9) {
        handle.execute(
          "ALTER TABLE schedule_blocks ADD COLUMN colour TEXT NOT NULL DEFAULT 'blue' CHECK(colour IN ('blue','orange','green','red'))",
        );
      }
      if (old < 11) {
        if (old < 10) {
          handle.execute(
            'ALTER TABLE academic_events ADD COLUMN $_planningColourColumn',
          );
        } else {
          _rebuildPlanningTable('academic_events', '''
 id TEXT PRIMARY KEY, title TEXT NOT NULL CHECK(length(trim(title)) BETWEEN 1 AND 120),
 event_date TEXT NOT NULL, event_type TEXT NOT NULL CHECK(event_type IN ('exam','test','project','presentation','deadline','other')),
 note TEXT NOT NULL CHECK(length(note)<=2000), created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT,
 $_planningColourColumn
''');
        }
        _rebuildPlanningTable('schedule_blocks', '''
 id TEXT PRIMARY KEY, title TEXT NOT NULL CHECK(length(trim(title)) BETWEEN 1 AND 120),
 weekday INTEGER NOT NULL CHECK(weekday BETWEEN 1 AND 7),
 start_minute INTEGER NOT NULL CHECK(typeof(start_minute)='integer' AND start_minute>=0 AND start_minute<1440),
 end_minute INTEGER NOT NULL CHECK(typeof(end_minute)='integer' AND end_minute>start_minute AND end_minute<=1440),
 created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT,
 description TEXT CHECK(description IS NULL OR length(description)<=2000),
 $_planningColourColumn
''');
      }
      if (old < 12) _createToday();
      if (old < 13) _addTodayCarryover();
      handle.execute('PRAGMA user_version = $version');
    });
  }

  void _addTodayCarryover() {
    final columns = handle
        .select('PRAGMA table_info(todo_tasks)')
        .map((row) => row['name']);
    if (!columns.contains('today_decisions')) {
      handle.execute('''
ALTER TABLE todo_tasks ADD COLUMN today_decisions TEXT NOT NULL DEFAULT '{}'
 CHECK(json_valid(today_decisions) AND json_type(today_decisions)='object');
''');
    }
    handle.execute('''
ALTER TABLE today_items ADD COLUMN lineage TEXT REFERENCES today_items(id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE today_items ADD COLUMN carry_enabled INTEGER NOT NULL DEFAULT 0 CHECK(carry_enabled IN (0,1));
ALTER TABLE today_items ADD COLUMN manual INTEGER NOT NULL DEFAULT 1 CHECK(manual IN (0,1));
ALTER TABLE today_items ADD COLUMN legacy_completed_at TEXT
 CHECK(legacy_completed_at IS NULL OR (todo_task_id IS NOT NULL AND julianday(legacy_completed_at) IS NOT NULL));
ALTER TABLE today_items ADD COLUMN decision TEXT
 CHECK(decision IS NULL OR (todo_task_id IS NULL AND json_valid(decision) AND json_type(decision)='array'));
ALTER TABLE today_items ADD COLUMN field_versions TEXT NOT NULL DEFAULT '{}'
 CHECK(json_valid(field_versions) AND json_type(field_versions)='object');

CREATE UNIQUE INDEX today_logical_date ON today_items(COALESCE(todo_task_id,lineage,id),plan_date);
CREATE INDEX today_rollover_dates ON today_items(plan_date) WHERE carry_enabled=1 AND removed_at IS NULL;
CREATE INDEX today_standalone_lineage ON today_items(lineage,plan_date) WHERE lineage IS NOT NULL;
CREATE TRIGGER today_lineage_insert BEFORE INSERT ON today_items
WHEN (NEW.lineage IS NOT NULL AND (NEW.todo_task_id IS NOT NULL OR NEW.lineage=NEW.id
       OR EXISTS(SELECT 1 FROM today_items WHERE id=NEW.lineage
                 AND (lineage IS NOT NULL OR todo_task_id IS NOT NULL OR plan_date>=NEW.plan_date))))
  OR (NEW.lineage IS NULL AND EXISTS(SELECT 1 FROM today_items WHERE lineage=NEW.id
      AND (NEW.todo_task_id IS NOT NULL OR NEW.plan_date>=plan_date)))
BEGIN SELECT RAISE(ABORT,'Invalid Today lineage'); END;
CREATE TRIGGER today_lineage_immutable BEFORE UPDATE ON today_items
WHEN NEW.lineage IS NOT OLD.lineage
BEGIN SELECT RAISE(ABORT,'Invalid Today lineage'); END;

UPDATE sync_meta SET value='1' WHERE key='applying';
UPDATE today_items SET legacy_completed_at=(SELECT completed_at FROM todo_tasks WHERE id=todo_task_id)
 WHERE todo_task_id IS NOT NULL;
UPDATE sync_meta SET value='0' WHERE key='applying';
''');
  }

  void _createToday() {
    handle.execute('''
CREATE TABLE today_items (
 id TEXT PRIMARY KEY NOT NULL CHECK(
   id GLOB '????????-????-????-????-????????????' AND
   length(replace(id,'-',''))=32 AND lower(replace(id,'-','')) NOT GLOB '*[^0-9a-f]*'
 ),
 plan_date TEXT NOT NULL CHECK(
   plan_date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' AND
   plan_date >= '1900-01-01' AND date(plan_date,'+0 days') IS plan_date
 ),
 todo_task_id TEXT REFERENCES todo_tasks(id),
 text TEXT,
 position INTEGER NOT NULL CHECK(typeof(position)='integer' AND position>=0),
 start_minute INTEGER, end_minute INTEGER,
 colour TEXT NOT NULL DEFAULT 'black' CHECK(colour IN ('blue','orange','green','red','black','yellow')),
 completed_at TEXT CHECK(completed_at IS NULL OR julianday(completed_at) IS NOT NULL),
 removed_at TEXT CHECK(removed_at IS NULL OR julianday(removed_at) IS NOT NULL),
 created_at TEXT NOT NULL CHECK(julianday(created_at) IS NOT NULL),
 updated_at TEXT NOT NULL CHECK(julianday(updated_at) IS NOT NULL),
 CHECK((todo_task_id IS NULL AND text IS NOT NULL AND length(text)>0
        AND text=trim(text,char(9,10,11,12,13,32)))
    OR (todo_task_id IS NOT NULL AND text IS NULL AND completed_at IS NULL)),
 CHECK((start_minute IS NULL AND end_minute IS NULL)
    OR (typeof(start_minute)='integer' AND typeof(end_minute)='integer'
        AND 0<=start_minute AND start_minute<end_minute AND end_minute<=1440)),
 UNIQUE(plan_date,todo_task_id)
);
CREATE INDEX today_items_order ON today_items(plan_date,position,id) WHERE removed_at IS NULL;
CREATE INDEX today_items_source ON today_items(todo_task_id);
CREATE TRIGGER today_items_identity BEFORE UPDATE ON today_items
WHEN NEW.plan_date<>OLD.plan_date OR NEW.todo_task_id IS NOT OLD.todo_task_id
  OR (OLD.todo_task_id IS NULL AND OLD.removed_at IS NOT NULL AND NEW.removed_at IS NULL)
BEGIN SELECT RAISE(ABORT,'Invalid Today identity or restoration'); END;
''');
    for (final event in ['INSERT', 'UPDATE']) {
      handle.execute('''
CREATE TRIGGER sync_today_items_${event.toLowerCase()} AFTER $event ON today_items
WHEN (SELECT value FROM sync_meta WHERE key='applying')='0'
BEGIN
 UPDATE sync_meta SET value=CAST(value AS INTEGER)+1 WHERE key='clock';
 INSERT INTO sync_records (table_name,record_id,version,writer,dirty,history)
 VALUES ('today_items',NEW.id,(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock'),(SELECT value FROM sync_meta WHERE key='device'),1,
 json_object((SELECT value FROM sync_meta WHERE key='device'),(SELECT CAST(value AS INTEGER) FROM sync_meta WHERE key='clock')))
 ON CONFLICT(table_name,record_id) DO UPDATE SET
 history=json_set(json_set(sync_records.history,'\$.'||json_quote(sync_records.writer),sync_records.version),'\$.'||json_quote(excluded.writer),excluded.version),
 version=excluded.version,writer=excluded.writer,dirty=1;
 UPDATE sync_meta SET value='0' WHERE key='pristine_seed';
END;
''');
    }
  }

  void _rebuildPlanningTable(String table, String columns) {
    final schema = handle.select(
      "SELECT sql FROM sqlite_master WHERE tbl_name=? AND type IN ('index','trigger') AND sql IS NOT NULL ORDER BY type,name",
      [table],
    );
    // Copy rows before restoring triggers to preserve existing sync stamps
    handle.execute('''
CREATE TABLE ${table}_next ($columns);
INSERT INTO ${table}_next SELECT * FROM $table;
DROP TABLE $table;
ALTER TABLE ${table}_next RENAME TO $table;
''');
    for (final row in schema) {
      handle.execute(row['sql'] as String);
    }
  }

  void close() => handle.close();
}
