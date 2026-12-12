package dev.trackstudy.trackstudy

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextPaint
import android.text.TextUtils
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import kotlin.math.ceil
import kotlin.math.roundToInt

internal data class WidgetSize(val width: Int, val height: Int) {
    companion object {
        fun of(context: Context, manager: AppWidgetManager, id: Int): WidgetSize {
            val options = manager.getAppWidgetOptions(id)
            val landscape = context.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
            val widthKey = if (landscape) AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH
                else AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH
            val heightKey = if (landscape) AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT
                else AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT
            val width = options.getInt(widthKey, 260)
            val height = options.getInt(heightKey, 220)
            if (Build.VERSION.SDK_INT >= 31) {
                @Suppress("DEPRECATION")
                val sizes = options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
                val nearest = sizes?.minByOrNull {
                    kotlin.math.abs(it.width - width) + kotlin.math.abs(it.height - height)
                }
                if (nearest != null) return WidgetSize(nearest.width.roundToInt(), nearest.height.roundToInt())
            }
            return WidgetSize(width, height)
        }
    }
}

internal class WidgetPalette(val dark: Boolean) {
    val text = if (dark) 0xfff4f4f4.toInt() else 0xff202830.toInt()
    val muted = if (dark) 0xffbcc7d7.toInt() else 0xff475569.toInt()
    val grid = if (dark) 0xff3d4859.toInt() else 0xffd5dde7.toInt()
    val accent = if (dark) 0xff9ccaff.toInt() else 0xff175faf.toInt()
    val selected = if (dark) 0xff294c73.toInt() else 0xffdbeaff.toInt()
    val surface = if (dark) R.drawable.widget_surface_dark else R.drawable.widget_surface
    val timeLine = if (dark) 0xffffb5ae.toInt() else 0xffad282d.toInt()
    fun background(colour: String): Int = when (colour) {
        "black" -> 0xff101114
        "orange" -> if (dark) 0xff513d2b else 0xfff4e2cf
        "green" -> if (dark) 0xff2d4536 else 0xffddebdd
        "red" -> if (dark) 0xff513237 else 0xfff2dddf
        "yellow" -> if (dark) 0xff5a4f20 else 0xfff4e9a9
        else -> if (dark) 0xff293e56 else 0xffdce8f5
    }.toInt()

    fun foreground(colour: String) = if (colour == "black") 0xfff4f4f4.toInt() else text

    companion object {
        fun resolve(context: Context, theme: String?) = WidgetPalette(when (theme) {
            "dark" -> true
            "light" -> false
            else -> context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
                Configuration.UI_MODE_NIGHT_YES
        })
    }
}

internal fun RemoteViews.widgetHeader(
    palette: WidgetPalette, heading: String, description: String, addDescription: String, unavailable: Boolean,
) {
    setInt(R.id.widget_root, "setBackgroundResource", palette.surface)
    setTextViewText(R.id.widget_heading, heading)
    setTextColor(R.id.widget_heading, palette.text)
    setContentDescription(R.id.widget_heading, description)
    setTextColor(R.id.widget_add, palette.accent)
    setContentDescription(R.id.widget_add, addDescription)
    setTextColor(R.id.widget_error, palette.muted)
    setViewVisibility(R.id.widget_error, if (unavailable) View.VISIBLE else View.GONE)
}

internal object MonthViews {
    private val weekdayIds = intArrayOf(R.id.widget_weekday_0, R.id.widget_weekday_1, R.id.widget_weekday_2,
        R.id.widget_weekday_3, R.id.widget_weekday_4, R.id.widget_weekday_5, R.id.widget_weekday_6)
    private val cellIds = intArrayOf(R.id.widget_cell_0, R.id.widget_cell_1, R.id.widget_cell_2,
        R.id.widget_cell_3, R.id.widget_cell_4, R.id.widget_cell_5, R.id.widget_cell_6)
    private val dayIds = intArrayOf(R.id.widget_day_0, R.id.widget_day_1, R.id.widget_day_2, R.id.widget_day_3,
        R.id.widget_day_4, R.id.widget_day_5, R.id.widget_day_6)
    private val eventIds = intArrayOf(R.id.widget_events_0, R.id.widget_events_1, R.id.widget_events_2,
        R.id.widget_events_3, R.id.widget_events_4, R.id.widget_events_5, R.id.widget_events_6)
    private val weekdays = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

    fun render(
        context: Context, size: WidgetSize, palette: WidgetPalette, shown: WidgetDay, today: WidgetDay,
        data: WidgetDatabase.Data<WidgetEvent>?,
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_monthly)
        val label = shown.label(if (size.width < 262) "MMM yyyy" else "MMMM yyyy")
        views.widgetHeader(palette, label, "$label. Return to current month", "Add event", data == null)
        views.setTextColor(R.id.widget_previous, palette.accent)
        views.setTextColor(R.id.widget_next, palette.accent)
        views.setContentDescription(R.id.widget_previous, "Previous month")
        views.setContentDescription(R.id.widget_next, "Next month")
        val headers = RemoteViews(context.packageName, R.layout.widget_weekdays)
        weekdays.forEachIndexed { index, text ->
            headers.setTextViewText(weekdayIds[index], text)
            headers.setTextColor(weekdayIds[index], palette.muted)
        }
        views.removeAllViews(R.id.widget_weekdays)
        views.addView(R.id.widget_weekdays, headers)
        views.removeAllViews(R.id.widget_calendar)
        val cells = WidgetPlanning.monthCells(shown)
        val events = data?.items.orEmpty().groupBy(WidgetEvent::date)
        val cellWidth = (size.width - 8) / 7f - 6
        val cellHeight = (size.height - 72 - if (data == null) 24 else 0) / (cells.size / 7f) - 2
        val fontScale = context.resources.configuration.fontScale.coerceAtLeast(1f)
        cells.chunked(7).forEach { week ->
            val row = RemoteViews(context.packageName, R.layout.widget_week)
            week.forEachIndexed { column, day ->
                if (day == null) return@forEachIndexed
                val isToday = shown.copy(day = day) == today
                val list = events[day].orEmpty()
                row.setInt(cellIds[column], "setBackgroundColor", if (isToday) palette.selected else Color.TRANSPARENT)
                row.setTextViewText(dayIds[column], if (isToday) "•$day" else day.toString())
                row.setTextColor(dayIds[column], palette.text)
                val description = buildString {
                    if (isToday) append("Today, ")
                    append(shown.copy(day = day).label("d MMMM"))
                    if (list.isNotEmpty()) {
                        append(", ${list.size} ${if (list.size == 1) "event" else "events"}: ")
                        append(list.take(5).joinToString { it.title })
                    }
                }
                row.setContentDescription(cellIds[column], description)
                if (list.isNotEmpty() && cellHeight < 23 * fontScale) {
                    val dayMarker = SpannableStringBuilder(if (isToday) "•$day" else day.toString()).apply {
                        val count = if (list.size <= 9) "+${list.size}" else "+"
                        appendStyled(count, ForegroundColorSpan(palette.accent))
                    }
                    row.setTextViewText(dayIds[column], dayMarker)
                } else if (list.isNotEmpty()) {
                    row.setTextViewText(eventIds[column], eventText(list, cellWidth, fontScale, palette))
                    row.setTextColor(eventIds[column], palette.text)
                }
            }
            views.addView(R.id.widget_calendar, row)
        }
        return views
    }

    private fun eventText(events: List<WidgetEvent>, width: Float, scale: Float, palette: WidgetPalette): CharSequence {
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 10 * scale }
        val first = events.first()
        val summary = SpannableStringBuilder()
        if (width >= 53 * scale) {
            val overflow = if (events.size > 1) " +${events.size - 1}" else ""
            val title = TextUtils.ellipsize(first.title, paint, (width - paint.measureText(overflow)).coerceAtLeast(0f),
                TextUtils.TruncateAt.END)
            summary.appendStyled(title, BackgroundColorSpan(palette.background(first.colour)),
                ForegroundColorSpan(palette.foreground(first.colour)))
            summary.append(overflow)
        } else {
            val shown = if (width >= 32 * scale) minOf(3, events.size) else 1
            for (event in events.take(shown)) {
                summary.appendStyled("•", BackgroundColorSpan(palette.background(event.colour)),
                    ForegroundColorSpan(palette.foreground(event.colour)))
            }
            if (events.size > shown) summary.append("+${events.size - shown}")
        }
        return summary
    }

    private fun SpannableStringBuilder.appendStyled(text: CharSequence, vararg spans: Any) {
        val start = length
        append(text)
        for (span in spans) setSpan(span, start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }
}

internal object TimelineViews {
    fun row(
        context: Context, index: Int, widthDp: Int, palette: WidgetPalette, minute: Int,
        placements: List<TimelinePlacement>,
    ): RemoteViews {
        val density = context.resources.displayMetrics.density.coerceIn(1f, 3f)
        val fontScale = context.resources.configuration.fontScale.coerceIn(1f, 1.8f)
        val width = (widthDp - 8).coerceIn(108, 600).toFloat()
        val height = WidgetPlanning.ROW_DP.toFloat()
        val bitmap = Bitmap.createBitmap(ceil(width * density).toInt(), ceil(height * density).toInt(),
            Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap).apply { scale(density, density) }
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG)
        val gutter = 37f * fontScale
        val span = width - gutter - 3
        val start = index * WidgetPlanning.ROW_MINUTES
        val heading = WidgetPlanning.minuteLabel(start)
        val visible = placements.mapNotNull { placement ->
            WidgetPlanning.clip(placement.block, index)?.let { placement to it }
        }
        fun y(offset: Int) = offset * height / WidgetPlanning.ROW_MINUTES
        paint.color = palette.grid
        paint.strokeWidth = if (index % 2 == 0) 1f else 0.5f
        canvas.drawLine(gutter, 0.5f, width, 0.5f, paint)
        canvas.drawLine(gutter, 0f, gutter, height, paint)
        paint.color = palette.muted
        paint.textSize = 10 * fontScale
        if (index % 2 == 0) canvas.drawText(heading, 2f, 12 * fontScale, paint)
        if (index == WidgetPlanning.ROW_COUNT - 1) canvas.drawText("24:00", 2f, height - 2, paint)

        val capacity = (span / (60 * fontScale)).toInt().coerceIn(1, 3)
        var hidden = 0
        for ((placement, clip) in visible) {
            val block = placement.block
            val overflow = placement.count > capacity
            val lanes = if (overflow) capacity + 1 else placement.count
            if (overflow && placement.lane >= capacity) {
                hidden++
                continue
            }
            val laneWidth = span / lanes
            val left = gutter + placement.lane * laneWidth + 2
            val right = left + laneWidth - 3
            val top = y(clip.first)
            val bottom = y(clip.last + 1)
            paint.color = palette.background(block.colour)
            paint.style = Paint.Style.FILL
            canvas.drawRoundRect(left, top, right, bottom, 3f, 3f, paint)
            if (block.colour == "black" && palette.dark) {
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = 0.8f
                paint.color = palette.muted
                canvas.drawRoundRect(left, top, right, bottom, 3f, 3f, paint)
                paint.style = Paint.Style.FILL
            }
            paint.color = palette.foreground(block.colour)
            paint.typeface = Typeface.DEFAULT_BOLD
            paint.textSize = 11 * fontScale
            if (bottom - top >= 14 * fontScale) {
                val title = TextUtils.ellipsize(block.title, paint, (right - left - 6).coerceAtLeast(0f),
                    TextUtils.TruncateAt.END).toString()
                canvas.drawText(title, left + 3, top + 11 * fontScale, paint)
                if (bottom - top >= 29 * fontScale) {
                    paint.typeface = Typeface.DEFAULT
                    paint.textSize = 9 * fontScale
                    val range = "${WidgetPlanning.minuteLabel(block.start)}-${WidgetPlanning.minuteLabel(block.end)}"
                    if (paint.measureText(range) <= right - left - 6) {
                        canvas.drawText(range, left + 3, top + 24 * fontScale, paint)
                    }
                }
            }
        }
        if (hidden > 0) {
            paint.color = palette.accent
            paint.typeface = Typeface.DEFAULT_BOLD
            paint.textSize = 10 * fontScale
            val label = "+$hidden"
            canvas.drawText(label, width - paint.measureText(label) - 3, height - 5, paint)
        }
        val now = minute in start until start + WidgetPlanning.ROW_MINUTES
        if (now) {
            val line = y(minute - start).coerceAtLeast(1f)
            paint.color = if (palette.dark) Color.BLACK else Color.WHITE
            paint.strokeWidth = 3.5f
            canvas.drawLine(gutter, line, width, line, paint)
            paint.color = palette.timeLine
            paint.strokeWidth = 1.5f
            canvas.drawLine(gutter, line, width, line, paint)
            canvas.drawCircle(gutter, line, 2.4f, paint)
        }
        return RemoteViews(context.packageName, R.layout.widget_timeline_row).apply {
            setImageViewBitmap(R.id.widget_timeline_image, bitmap)
            setContentDescription(R.id.widget_timeline_image, buildString {
                append(heading)
                if (now) append(", current time ${WidgetPlanning.minuteLabel(minute)}")
                for ((placement, _) in visible.take(20)) {
                    val block = placement.block
                    append(", ${block.title}, ${WidgetPlanning.minuteLabel(block.start)} to ${WidgetPlanning.minuteLabel(block.end)}")
                }
                if (visible.size > 20) append(", and ${visible.size - 20} more")
            })
        }
    }
}
