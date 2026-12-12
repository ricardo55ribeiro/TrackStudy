package dev.trackstudy.trackstudy

import android.app.Activity
import android.app.Instrumentation
import android.database.sqlite.SQLiteDatabase
import android.os.Bundle
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

class WidgetInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            runCases()
            result.putString(REPORT_KEY_STREAMRESULT, "\nOK (8 widget checks)\n")
            finish(Activity.RESULT_OK, result)
        } catch (error: Throwable) {
            result.putString(REPORT_KEY_STREAMRESULT, "\n${error.stackTraceToString()}\n")
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun runCases() {
        val file = File(targetContext.cacheDir, "planning.sqlite")
        val expected = JSONObject(File(targetContext.cacheDir, "planning.json").readText())
        val date = WidgetDay.parse(expected.getString("date"))!!
        val theme = expected.getString("theme")
        val before = file.readBytes()

        // 1. The native daily query and the Dart schedule projection agree
        val daily = (WidgetDatabase.daily(file, date) as WidgetDatabase.Read.Ready).data
        val blocks = JSONArray(daily.items.map { JSONArray(listOf(it.id, it.title, it.start, it.end, it.colour)) })
        check(daily.theme == theme && blocks.toString() == expected.getJSONArray("blocks").toString())

        // 2. The native monthly query and the Dart event projection agree
        val monthly = (WidgetDatabase.monthly(file, date) as WidgetDatabase.Read.Ready).data
        val events = JSONArray(monthly.items.map { JSONArray(listOf(it.date, it.title, it.colour)) })
        check(monthly.theme == theme && events.toString() == expected.getJSONArray("events").toString())

        // 3. Read-only rendering did not modify the database or its metadata
        check(file.readBytes().contentEquals(before))

        // 4. A missing database is not created and incompatible schemas are distinct from empty data
        val missing = File(file.parentFile, "missing-widget-fixture.sqlite")
        check(WidgetDatabase.daily(missing, date) == WidgetDatabase.Read.Unavailable)
        check(!missing.exists())
        val incompatible = File.createTempFile("widget-incompatible-", ".sqlite", file.parentFile)
        try {
            SQLiteDatabase.openOrCreateDatabase(incompatible, null).use { it.version = 11 }
            check(WidgetDatabase.monthly(incompatible, date) == WidgetDatabase.Read.Unavailable)
        } finally {
            check(incompatible.delete())
        }

        // 5. A concurrent writer leaves the last committed projection visible until commit
        SQLiteDatabase.openDatabase(file.path, null,
            SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.ENABLE_WRITE_AHEAD_LOGGING).use { writer ->
            writer.beginTransactionNonExclusive()
            try {
                writer.execSQL("UPDATE preferences SET value='dark' WHERE key='theme'")
                check((WidgetDatabase.daily(file, date) as WidgetDatabase.Read.Ready).data.theme == theme)
                writer.setTransactionSuccessful()
            } finally {
                writer.endTransaction()
            }
            try {
                check((WidgetDatabase.monthly(file, date) as WidgetDatabase.Read.Ready).data.theme == "dark")
            } finally {
                writer.execSQL("UPDATE preferences SET value=? WHERE key='theme'", arrayOf(theme))
            }
        }

        // 6. Date bounds, leap years, Monday-first cells and year transitions
        check(WidgetDay.parse("1900-02-29") == null)
        check(WidgetDay.parse("2000-02-29") != null)
        check(WidgetDay.parse("1899-12-31") == null)
        check(WidgetPlanning.monthCells(WidgetDay(2021, 2, 1)).size == 28)
        check(WidgetPlanning.monthCells(WidgetDay(2024, 2, 1)).take(4) == listOf(null, null, null, 1))
        check(WidgetPlanning.monthCells(WidgetDay(2024, 2, 1)).size == 35)
        check(WidgetPlanning.monthCells(WidgetDay(2026, 8, 1)).size == 42)
        check(WidgetDay(2026, 12, 1).monthBy(1) == WidgetDay(2027, 1, 1))
        check(WidgetDay(2027, 1, 1).monthBy(-1) == WidgetDay(2026, 12, 1))
        check(WidgetDay(9999, 12, 1).monthBy(1) == WidgetDay(9999, 12, 1))

        // 7. Minute boundaries, concurrent lanes, short blocks and edge centering
        val lane = WidgetPlanning.layout(daily.items)
        check(lane.first().block.start == 0 && lane.last().block.end == 1440)
        val long = lane.single { it.block.title == "Read research" }
        check(long.count > 1)
        check(WidgetPlanning.clip(long.block, 18) == 12..29)
        check(WidgetPlanning.clip(long.block, 21) == 0..12)
        val short = lane.single { it.block.title == "Rescheduled task" }
        check(WidgetPlanning.clip(short.block, 20) == 12..12)
        check(WidgetPlanning.clip(short.block, 21) == null)
        check(WidgetPlanning.centerRows(0, 340) == 0..4)
        check(WidgetPlanning.centerRows(1439, 340) == 43..47)
        check(WidgetPlanning.centerRows(1439, 105) == 47..47)
        check(WidgetPlanning.minuteLabel(1440) == "24:00")

        // 8. A newer interaction or an open editor keeps the browsed month
        check(!WidgetPlanning.monthExpired(120_000L, 119_000L, false))
        check(!WidgetPlanning.monthExpired(240_000L, 1_000L, true))
        check(WidgetPlanning.monthExpired(241_000L, 121_000L, false))
        check(WidgetPlanning.monthExpired(1_000L, 121_000L, false))
        check(!WidgetPlanning.scrollInactivityReported(0L, 241_000L, 241_000L))
        check(!WidgetPlanning.scrollInactivityReported(1_000L, 1_000L, 241_000L))
        check(!WidgetPlanning.scrollInactivityReported(121_000L, 200_000L, 241_000L))
        check(WidgetPlanning.scrollInactivityReported(1_000L, 121_000L, 122_000L))
    }
}
