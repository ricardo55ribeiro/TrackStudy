package dev.trackstudy.trackstudy

import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.GregorianCalendar
import java.util.Locale
import java.util.TimeZone

internal data class WidgetDay(val year: Int, val month: Int, val day: Int) {
    val key get() = String.format(Locale.ROOT, "%04d-%02d-%02d", year, month, day)
    val first get() = copy(day = 1)
    val last get() = copy(day = calendar().getActualMaximum(Calendar.DAY_OF_MONTH))
    val weekday get() = (calendar().get(Calendar.DAY_OF_WEEK) + 5) % 7 + 1

    fun monthBy(delta: Int): WidgetDay = from(first.calendar().apply {
        add(Calendar.MONTH, delta)
    }).let { if (it.year in 1900..9999) it else first }

    fun label(pattern: String): String = SimpleDateFormat(pattern, Locale.US).apply {
        timeZone = utc
    }.format(calendar().time)

    private fun calendar() = GregorianCalendar(utc).apply {
        clear()
        isLenient = false
        set(year, month - 1, day)
    }

    companion object {
        private val utc = TimeZone.getTimeZone("UTC")
        fun from(clock: Calendar) = WidgetDay(
            clock.get(Calendar.YEAR), clock.get(Calendar.MONTH) + 1, clock.get(Calendar.DAY_OF_MONTH),
        )

        fun parse(key: String?): WidgetDay? {
            if (key == null || !Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}").matches(key)) return null
            val date = WidgetDay(key.take(4).toInt(), key.substring(5, 7).toInt(), key.takeLast(2).toInt())
            return runCatching {
                if (date.year !in 1900..9999) return null
                date.calendar().time
                date
            }.getOrNull()
        }
    }
}

internal data class TimelineBlock(val id: String, val title: String, val start: Int, val end: Int, val colour: String)
internal data class WidgetEvent(val date: Int, val title: String, val colour: String)
internal data class TimelinePlacement(val block: TimelineBlock, val lane: Int, val count: Int)

internal object WidgetPlanning {
    const val ROW_MINUTES = 30
    const val ROW_COUNT = 48
    const val ROW_DP = 48
    const val HEADER_DP = 48
    const val INACTIVITY_MS = 120_000L

    fun monthCells(month: WidgetDay): List<Int?> {
        val offset = month.first.weekday - 1
        val days = month.last.day
        val weeks = (offset + days + 6) / 7
        return List(weeks * 7) { (it - offset + 1).takeIf { day -> day in 1..days } }
    }

    fun monthExpired(now: Long, interaction: Long, editing: Boolean): Boolean =
        !editing && (now < interaction || now - interaction >= INACTIVITY_MS)

    fun scrollInactivityReported(lastScroll: Long, reportEnd: Long, now: Long): Boolean =
        lastScroll > 0 && reportEnd <= now && reportEnd - lastScroll >= INACTIVITY_MS

    fun centerRows(minute: Int, heightDp: Int): IntRange {
        val visible = ((heightDp - HEADER_DP - 8) / ROW_DP).coerceIn(1, ROW_COUNT)
        val first = (minute / ROW_MINUTES - visible / 2).coerceIn(0, ROW_COUNT - visible)
        return first until first + visible
    }

    fun clip(block: TimelineBlock, row: Int): IntRange? {
        val rowStart = row * ROW_MINUTES
        val start = maxOf(block.start - rowStart, 0)
        val end = minOf(block.end - rowStart, ROW_MINUTES)
        return if (start < end) start until end else null
    }

    fun layout(input: List<TimelineBlock>): List<TimelinePlacement> {
        val blocks = input.sortedWith(compareBy(TimelineBlock::start, TimelineBlock::end, TimelineBlock::id))
        val result = mutableListOf<TimelinePlacement>()
        val lanes = mutableListOf<Int>()
        val group = mutableListOf<Pair<TimelineBlock, Int>>()
        var groupEnd = 0
        fun finishGroup() {
            group.forEach { (block, lane) -> result.add(TimelinePlacement(block, lane, lanes.size)) }
            group.clear()
            lanes.clear()
        }
        for (block in blocks) {
            if (block.start >= groupEnd) finishGroup()
            val free = lanes.indexOfFirst { it <= block.start }
            val lane = if (free == -1) lanes.size else free
            if (free == -1) lanes.add(block.end) else lanes[lane] = block.end
            group.add(block to lane)
            groupEnd = maxOf(groupEnd, block.end)
        }
        finishGroup()
        return result
    }

    fun minuteLabel(minute: Int) = String.format(Locale.ROOT, "%02d:%02d", minute / 60, minute % 60)
}
