package dev.trackstudy.trackstudy

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import android.system.Os
import java.io.File

internal object WidgetDatabase {
    private const val SCHEMA = 13

    data class Source(val file: File, val device: Long, val inode: Long)
    data class Data<T>(val theme: String, val items: List<T>)
    sealed interface Read<out T> {
        data class Ready<T>(val source: Source, val data: Data<T>) : Read<T>
        data object Unavailable : Read<Nothing>
        data class Retry(val source: Source) : Read<Nothing>
    }

    fun path(context: Context) = File(context.filesDir, "TrackStudy/trackstudy.sqlite")

    private fun source(file: File): Source? = runCatching {
        Os.stat(file.path).let { Source(file, it.st_dev, it.st_ino) }
    }.getOrNull()

    private fun <T> read(file: File, query: (SQLiteDatabase) -> Data<T>?): Read<T> {
        val before = source(file) ?: return Read.Unavailable
        return try {
            val data = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                if (db.version == SCHEMA) query(db) else null
            }
            when {
                before != source(file) -> Read.Unavailable
                data == null -> Read.Unavailable
                else -> Read.Ready(before, data)
            }
        } catch (_: SQLiteException) {
            if (source(file) == before) Read.Retry(before) else Read.Unavailable
        } catch (_: SecurityException) {
            Read.Unavailable
        }
    }

    // Both branches use the same SQLite statement snapshot, including the theme
    private val dailySql = """
        WITH settings AS (
          SELECT COALESCE((SELECT value FROM preferences WHERE key='theme'),'system') AS theme
          WHERE (SELECT value FROM preferences WHERE key='initialized')='yes'
        ), blocks AS (
          SELECT id,title,start_minute,end_minute,colour FROM schedule_blocks
          WHERE weekday=? AND deleted_at IS NULL
          UNION ALL
          SELECT 'today:' || i.id, COALESCE(t.text,i.text),i.start_minute,i.end_minute,i.colour
          FROM today_items i LEFT JOIN todo_tasks t ON i.todo_task_id=t.id
          LEFT JOIN todo_topics p ON p.id=t.topic_id
          WHERE i.plan_date=? AND i.removed_at IS NULL AND i.start_minute IS NOT NULL
            AND (i.todo_task_id IS NULL OR (p.id IS NOT NULL AND t.deleted_at IS NULL AND p.deleted_at IS NULL))
        )
        SELECT theme,id,title,start_minute,end_minute,colour FROM settings LEFT JOIN blocks ON 1
        ORDER BY start_minute,end_minute,id
    """.trimIndent()

    private val monthlySql = """
        WITH settings AS (
          SELECT COALESCE((SELECT value FROM preferences WHERE key='theme'),'system') AS theme
          WHERE (SELECT value FROM preferences WHERE key='initialized')='yes'
        )
        SELECT theme,event_date,title,colour FROM settings LEFT JOIN academic_events
        ON event_date BETWEEN ? AND ? AND deleted_at IS NULL
        ORDER BY event_date,title,id
    """.trimIndent()

    fun daily(file: File, day: WidgetDay): Read<TimelineBlock> = read(file) { db ->
        db.rawQuery(dailySql, arrayOf(day.weekday.toString(), day.key)).use { rows ->
            if (!rows.moveToFirst()) return@read null
            val theme = rows.getString(0)
            val blocks = buildList {
                do {
                    if (!rows.isNull(1)) add(TimelineBlock(
                        rows.getString(1), rows.getString(2), rows.getInt(3), rows.getInt(4), rows.getString(5),
                    ))
                } while (rows.moveToNext())
            }
            Data(theme, blocks)
        }
    }

    fun monthly(file: File, month: WidgetDay): Read<WidgetEvent> = read(file) { db ->
        db.rawQuery(monthlySql, arrayOf(month.first.key, month.last.key)).use { rows ->
            if (!rows.moveToFirst()) return@read null
            val theme = rows.getString(0)
            val events = buildList {
                do {
                    if (!rows.isNull(1)) add(WidgetEvent(
                        rows.getString(1).takeLast(2).toInt(), rows.getString(2), rows.getString(3),
                    ))
                } while (rows.moveToNext())
            }
            Data(theme, events)
        }
    }
}
