package dev.trackstudy.trackstudy

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import androidx.annotation.Keep
import java.util.Calendar

class DailyScheduleWidget : PlanningWidgetProvider()
class MonthlyViewWidget : PlanningWidgetProvider()

abstract class PlanningWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        dispatch(context) { WidgetUpdates.refresh(it, rebind = ids.toSet()) }
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        dispatch(context) { WidgetUpdates.refresh(it, rebind = setOf(id)) }
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        dispatch(context) { WidgetUpdates.remove(it, ids) }
    }

    override fun onDisabled(context: Context) {
        dispatch(context) { WidgetUpdates.refresh(it) }
    }
}

class WidgetEvents : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        dispatch(context) {
            when (intent.action) {
                WidgetUpdates.DATA -> WidgetUpdates.dataChanged(it)
                WidgetUpdates.TIMER -> WidgetUpdates.refresh(it, checkDeadlines = true)
                WidgetUpdates.RECENTER, WidgetUpdates.PREVIOUS, WidgetUpdates.NEXT, WidgetUpdates.CURRENT ->
                    WidgetUpdates.interact(it, intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1), intent.action!!)
                else -> WidgetUpdates.refresh(it, configuration = true)
            }
        }
    }

    companion object {
        // The existing Flutter JNI plugin supplies the application context in both engines
        @Keep @JvmStatic
        fun dataChanged(context: Context): Boolean {
            context.sendBroadcast(Intent(context, WidgetEvents::class.java).setAction(WidgetUpdates.DATA))
            return true
        }
    }
}

private fun BroadcastReceiver.dispatch(context: Context, action: (Context) -> Unit) {
    val pending = goAsync()
    WidgetUpdates.worker.post {
        try {
            safelyUpdateWidgets { action(context.applicationContext) }
        } finally {
            pending.finish()
        }
    }
}

private inline fun safelyUpdateWidgets(action: () -> Unit) {
    try {
        action()
    } catch (_: RuntimeException) {
        Log.w("TrackStudyWidgets", "Widget update could not be completed")
    }
}

internal object WidgetUpdates {
    const val DATA = "dev.trackstudy.widget.DATA"
    const val TIMER = "dev.trackstudy.widget.TIMER"
    const val RECENTER = "dev.trackstudy.widget.RECENTER"
    const val PREVIOUS = "dev.trackstudy.widget.PREVIOUS"
    const val NEXT = "dev.trackstudy.widget.NEXT"
    const val CURRENT = "dev.trackstudy.widget.CURRENT"
    const val SCROLL_TAG = 410

    val worker = Handler(HandlerThread("TrackStudy widgets").apply { start() }.looper)
    private data class Snapshot<T>(val key: WidgetDay, val source: WidgetDatabase.Source, val data: WidgetDatabase.Data<T>)
    private data class DailyView(val date: WidgetDay, val theme: Boolean, val available: Boolean, val size: WidgetSize)
    private data class MonthView(
        val today: WidgetDay, val shown: WidgetDay, val dark: Boolean, val size: WidgetSize,
        val fontScale: Float, val data: WidgetDatabase.Data<WidgetEvent>?,
    )
    private data class Center(val generation: Long, val date: WidgetDay, val scroll: Long, val automatic: Boolean)
    private data class Scroll(var latest: Long = 0, var centered: Long = 0)

    @Volatile private var daily: Snapshot<TimelineBlock>? = null
    @Volatile private var editingMonthId: Int? = null
    private val dailyViews = mutableMapOf<Int, DailyView>()
    private val monthCache = mutableMapOf<WidgetDay, Snapshot<WidgetEvent>>()
    private val monthViews = mutableMapOf<Int, MonthView>()
    private val scrolls = mutableMapOf<Int, Scroll>()
    private val centers = mutableMapOf<Int, Center>()
    private var generation = 0L
    private var pendingData: Runnable? = null
    private var renderedMinute = -1L
    private var monthPoll = -1L

    private fun prefs(context: Context) = context.getSharedPreferences("widget_navigation", Context.MODE_PRIVATE)
    private fun ids(context: Context, manager: AppWidgetManager, provider: Class<*>) =
        manager.getAppWidgetIds(ComponentName(context, provider)).toSet()

    fun monthEditor(context: Context, id: Int, opened: Boolean) {
        editingMonthId = if (opened) id else null
        worker.post {
            safelyUpdateWidgets {
                val settings = prefs(context)
                if (settings.contains("month.$id")) {
                    settings.edit().putLong("activity.$id", SystemClock.elapsedRealtime()).apply()
                }
                refresh(context)
            }
        }
    }

    fun dataChanged(context: Context) {
        if (pendingData != null) return
        pendingData = Runnable {
            pendingData = null
            safelyUpdateWidgets { refresh(context, dataChanged = true) }
        }.also { worker.postDelayed(it, 240) }
    }

    fun remove(context: Context, ids: IntArray) {
        val prefs = prefs(context).edit()
        for (id in ids) {
            prefs.remove("month.$id").remove("activity.$id").remove("daily.date.$id")
            dailyViews.remove(id)
            monthViews.remove(id)
            scrolls.remove(id)
            centers.remove(id)
        }
        prefs.apply()
        refresh(context)
    }

    fun interact(context: Context, id: Int, action: String) {
        val manager = AppWidgetManager.getInstance(context)
        if (action == RECENTER) {
            if (id in ids(context, manager, DailyScheduleWidget::class.java)) {
                refresh(context, explicitCenter = id)
            }
            return
        }
        if (id !in ids(context, manager, MonthlyViewWidget::class.java)) return
        val current = WidgetDay.from(Calendar.getInstance()).first
        val settings = prefs(context)
        val shown = WidgetDay.parse(settings.getString("month.$id", null)) ?: current
        val next = when (action) {
            PREVIOUS -> shown.monthBy(-1)
            NEXT -> shown.monthBy(1)
            else -> current
        }
        settings.edit().apply {
            if (next == current) remove("month.$id").remove("activity.$id")
            else putString("month.$id", next.key).putLong("activity.$id", SystemClock.elapsedRealtime())
        }.apply()
        refresh(context)
    }

    fun timeline(context: Context, date: WidgetDay): WidgetDatabase.Data<TimelineBlock>? =
        daily?.takeIf { it.key == date }?.data ?: when (val read = WidgetDatabase.daily(WidgetDatabase.path(context), date)) {
            is WidgetDatabase.Read.Ready -> read.data
            else -> null
        }

    private fun <T> snapshot(key: WidgetDay, read: WidgetDatabase.Read<T>, previous: Snapshot<T>?): Snapshot<T>? =
        when (read) {
            is WidgetDatabase.Read.Ready -> Snapshot(key, read.source, read.data)
            is WidgetDatabase.Read.Retry -> previous?.takeIf { it.key == key && it.source == read.source }
            WidgetDatabase.Read.Unavailable -> null
        }

    fun refresh(
        context: Context, rebind: Set<Int> = emptySet(), configuration: Boolean = false,
        checkDeadlines: Boolean = false, explicitCenter: Int? = null, dataChanged: Boolean = false,
    ) {
        val manager = AppWidgetManager.getInstance(context)
        val dailyIds = ids(context, manager, DailyScheduleWidget::class.java)
        val monthlyIds = ids(context, manager, MonthlyViewWidget::class.java)
        dailyViews.keys.retainAll(dailyIds)
        scrolls.keys.retainAll(dailyIds)
        centers.keys.retainAll(dailyIds)
        monthViews.keys.retainAll(monthlyIds)
        val clock = Calendar.getInstance()
        val today = WidgetDay.from(clock)
        val wall = clock.timeInMillis
        val elapsed = SystemClock.elapsedRealtime()
        val file = WidgetDatabase.path(context)
        val settings = prefs(context)
        var next = Long.MAX_VALUE

        if (dailyIds.isNotEmpty()) {
            val before = daily
            daily = snapshot(today, WidgetDatabase.daily(file, today), before.takeUnless { dataChanged })
            val palette = WidgetPalette.resolve(context, daily?.data?.theme)
            val observed = if (checkDeadlines || explicitCenter != null || rebind.isNotEmpty()) {
                WidgetInteractions.read(manager, wall)
            } else null
            for (id in dailyIds) {
                val old = dailyViews[id]
                val view = DailyView(today, palette.dark, daily != null, WidgetSize.of(context, manager, id))
                val bound = old != view || id in rebind || configuration
                val newDay = settings.getString("daily.date.$id", null) != today.key
                val full = id in rebind || !settings.contains("daily.date.$id")
                if (bound) {
                    val views = dailyViews(context, id, today, palette, daily == null, full)
                    if (full) manager.updateAppWidget(id, views)
                    else manager.partiallyUpdateAppWidget(id, views)
                    dailyViews[id] = view
                    settings.edit().putString("daily.date.$id", today.key).apply()
                }
                if (bound || before != daily || renderedMinute != wall / 60_000L) {
                    @Suppress("DEPRECATION")
                    manager.notifyAppWidgetViewDataChanged(id, R.id.widget_timeline)
                }
                val scroll = scrolls.getOrPut(id) { Scroll() }
                val activity = observed?.get(id)
                scroll.latest = maxOf(scroll.latest, activity?.lastScroll ?: 0L)
                val automatic = activity != null && scroll.latest > scroll.centered &&
                    WidgetPlanning.scrollInactivityReported(scroll.latest, activity.reportEnd, wall)
                if (newDay || id in rebind || explicitCenter == id || automatic) {
                    center(context, id, today, scroll.latest, automatic, delayed = full)
                }
            }
            renderedMinute = wall / 60_000L
            next = (wall / 60_000L + 1) * 60_000L
        } else {
            daily = null
        }

        if (monthlyIds.isNotEmpty()) {
            val current = today.first
            val used = mutableSetOf<WidgetDay>()
            val poll = wall / 1_800_000L
            val refreshData = dataChanged || configuration || monthPoll != poll ||
                monthViews.values.any { it.today != today }
            for (id in monthlyIds) {
                var shown = WidgetDay.parse(settings.getString("month.$id", null)) ?: current
                if (shown != current) {
                    val interaction = settings.getLong("activity.$id", 0)
                    if (checkDeadlines && WidgetPlanning.monthExpired(elapsed, interaction, editingMonthId == id)) {
                        settings.edit().remove("month.$id").remove("activity.$id").apply()
                        shown = current
                    } else if (editingMonthId != id) {
                        val remaining = interaction + WidgetPlanning.INACTIVITY_MS - elapsed
                        next = minOf(next, wall + remaining.coerceIn(1000L, WidgetPlanning.INACTIVITY_MS))
                    }
                }
                if (used.add(shown) && (refreshData || shown !in monthCache)) {
                    val previous = monthCache[shown].takeUnless { dataChanged }
                    val value = snapshot(shown, WidgetDatabase.monthly(file, shown), previous)
                    if (value == null) monthCache.remove(shown) else monthCache[shown] = value
                }
                val data = monthCache[shown]?.data
                val palette = WidgetPalette.resolve(context, data?.theme)
                val size = WidgetSize.of(context, manager, id)
                val view = MonthView(today, shown, palette.dark, size, context.resources.configuration.fontScale, data)
                if (monthViews[id] != view || id in rebind || configuration) {
                    val views = MonthViews.render(context, size, palette, shown, today, data)
                    views.setOnClickPendingIntent(R.id.widget_previous, action(context, id, PREVIOUS))
                    views.setOnClickPendingIntent(R.id.widget_next, action(context, id, NEXT))
                    views.setOnClickPendingIntent(R.id.widget_heading, action(context, id, CURRENT))
                    views.setOnClickPendingIntent(R.id.widget_add, WidgetEditorActivity.launch(context, id, true, shown))
                    manager.updateAppWidget(id, views)
                    monthViews[id] = view
                }
            }
            monthCache.keys.retainAll(used)
            monthPoll = poll
            val midnight = (clock.clone() as Calendar).apply {
                add(Calendar.DATE, 1)
                set(Calendar.HOUR_OF_DAY, 0)
                set(Calendar.MINUTE, 0)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }.timeInMillis
            // A sparse refresh also recovers a transient read or a missed commit signal
            val halfHour = (wall / 1_800_000L + 1) * 1_800_000L
            next = minOf(next, midnight, halfHour)
        } else {
            monthCache.clear()
        }
        val alarms = context.getSystemService(AlarmManager::class.java)
        val timer = action(context, 0, TIMER)
        if (next == Long.MAX_VALUE) alarms.cancel(timer) else alarms.set(AlarmManager.RTC, next, timer)
    }

    private fun dailyViews(
        context: Context, id: Int, today: WidgetDay, palette: WidgetPalette, unavailable: Boolean, bind: Boolean,
    ) = RemoteViews(context.packageName, R.layout.widget_daily).apply {
        val label = today.label("EEE, d MMM")
        widgetHeader(palette, label, "$label. Recenter on current time", "Add block", unavailable)
        setOnClickPendingIntent(R.id.widget_heading, action(context, id, RECENTER))
        setOnClickPendingIntent(R.id.widget_add, WidgetEditorActivity.launch(context, id, false, null))
        if (bind) {
            val service = Intent(context, TimelineService::class.java)
                .setData(Uri.parse("trackstudy-widget://timeline/$id"))
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            @Suppress("DEPRECATION")
            setRemoteAdapter(R.id.widget_timeline, service)
            WidgetInteractions.tag(this)
        }
    }

    private fun center(context: Context, id: Int, today: WidgetDay, scroll: Long, automatic: Boolean, delayed: Boolean) {
        val request = Center(++generation, today, scroll, automatic)
        centers[id] = request
        val manager = AppWidgetManager.getInstance(context)
        fun validClock(): Calendar? {
            if (centers[id] != request) return null
            val clock = Calendar.getInstance()
            if (today != WidgetDay.from(clock) || id !in ids(context, manager, DailyScheduleWidget::class.java)) return null
            val wall = clock.timeInMillis
            val activity = WidgetInteractions.read(manager, wall)?.get(id)
            if ((activity?.lastScroll ?: 0L) > scroll) return null
            if (automatic && !WidgetPlanning.scrollInactivityReported(scroll, activity?.reportEnd ?: 0L, wall)) return null
            return clock
        }
        fun scrollTo(row: Int) {
            manager.partiallyUpdateAppWidget(id, RemoteViews(context.packageName, R.layout.widget_daily).apply {
                setScrollPosition(R.id.widget_timeline, row)
            })
        }
        fun finish() {
            if (centers[id] == request) centers.remove(id)
        }
        val apply = Runnable {
            safelyUpdateWidgets {
                val clock = validClock()
                if (clock == null) {
                    finish()
                    return@safelyUpdateWidgets
                }
                val minute = clock.get(Calendar.HOUR_OF_DAY) * 60 + clock.get(Calendar.MINUTE)
                val target = WidgetPlanning.centerRows(minute, WidgetSize.of(context, manager, id).height)
                scrollTo(target.last)
                // Bring both edges into view so either direction can center the interval
                worker.postDelayed({
                    try {
                        safelyUpdateWidgets {
                            if (validClock() != null) {
                                if (target.first != target.last) scrollTo(target.first)
                                scrolls[id]?.centered = scroll
                            }
                        }
                    } finally {
                        finish()
                    }
                }, 550)
            }
        }
        if (delayed) worker.postDelayed(apply, 450) else apply.run()
    }

    private fun action(context: Context, id: Int, name: String): PendingIntent = PendingIntent.getBroadcast(
        context, id, Intent(context, WidgetEvents::class.java).setAction(name)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}

private object WidgetInteractions {
    data class Activity(val reportEnd: Long = 0, val lastScroll: Long = 0)
    private val supported get() = Build.VERSION.SDK_INT >= 36 && Build.VERSION.SDK_INT_FULL >= 3_600_001

    fun tag(views: RemoteViews) {
        if (!supported) return
        runCatching {
            RemoteViews::class.java.getMethod("setAppWidgetEventTag", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
                .invoke(views, R.id.widget_timeline, WidgetUpdates.SCROLL_TAG)
        }
    }

    fun read(manager: AppWidgetManager, now: Long): Map<Int, Activity>? {
        if (!supported) return null
        // These public APIs are in 36.1. The project still compiles against 36
        return runCatching {
            val events = AppWidgetManager::class.java.getMethod("queryAppWidgetEvents",
                Long::class.javaPrimitiveType, Long::class.javaPrimitiveType)
                .invoke(manager, now - 5 * 60_000L, now) as List<*>
            buildMap {
                for (event in events.filterNotNull()) {
                    val type = event.javaClass
                    val tags = type.getMethod("getScrolledIds").invoke(event) as? IntArray
                    val id = type.getMethod("getAppWidgetId").invoke(event) as Int
                    val end = (type.getMethod("getEnd").invoke(event) as java.time.Instant).toEpochMilli()
                    val previous = get(id) ?: Activity()
                    val scrolled = if (tags?.contains(WidgetUpdates.SCROLL_TAG) == true) end else 0L
                    put(id, Activity(maxOf(end, previous.reportEnd), maxOf(scrolled, previous.lastScroll)))
                }
            }
        }.getOrNull()
    }
}

class TimelineService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = TimelineFactory(
        applicationContext, intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1),
    )
}

private class TimelineFactory(private val context: Context, private val id: Int) : RemoteViewsService.RemoteViewsFactory {
    private data class Rows(val width: Int, val palette: WidgetPalette, val minute: Int, val placements: List<TimelinePlacement>)
    @Volatile private var rows: Rows? = null
    private var loaded: WidgetDatabase.Data<TimelineBlock>? = null
    private var placements = emptyList<TimelinePlacement>()

    override fun onCreate() = Unit
    override fun onDataSetChanged() {
        val clock = Calendar.getInstance()
        val data = WidgetUpdates.timeline(context, WidgetDay.from(clock))
        if (data != loaded) {
            placements = WidgetPlanning.layout(data?.items.orEmpty())
            loaded = data
        }
        rows = Rows(WidgetSize.of(context, AppWidgetManager.getInstance(context), id).width,
            WidgetPalette.resolve(context, data?.theme), clock.get(Calendar.HOUR_OF_DAY) * 60 + clock.get(Calendar.MINUTE),
            placements)
    }

    override fun getViewAt(position: Int): RemoteViews? = rows?.let {
        TimelineViews.row(context, position, it.width, it.palette, it.minute, it.placements)
    }
    override fun getCount() = WidgetPlanning.ROW_COUNT
    override fun getItemId(position: Int) = position.toLong()
    override fun hasStableIds() = true
    override fun getViewTypeCount() = 1
    override fun getLoadingView() = RemoteViews(context.packageName, R.layout.widget_timeline_row)
    override fun onDestroy() { rows = null }
}
