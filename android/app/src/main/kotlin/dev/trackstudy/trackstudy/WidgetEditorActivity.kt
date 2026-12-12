package dev.trackstudy.trackstudy

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Calendar

class WidgetEditorActivity : FlutterActivity() {
    private data class Request(val id: Int, val event: Boolean, val date: WidgetDay)
    private var request: Request? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        request = readRequest(savedInstanceState)
        super.onCreate(savedInstanceState)
        val opening = request
        if (opening == null) finishAndRemoveTask()
        else if (opening.event) WidgetUpdates.monthEditor(applicationContext, opening.id, true)
    }

    private fun readRequest(state: Bundle?): Request? {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1)
        val event = when (intent.action) {
            ADD_EVENT -> true
            ADD_BLOCK -> false
            else -> return null
        }
        val provider = if (event) MonthlyViewWidget::class.java else DailyScheduleWidget::class.java
        if (AppWidgetManager.getInstance(this).getAppWidgetInfo(id)?.provider != ComponentName(this, provider)) return null
        val today = WidgetDay.from(Calendar.getInstance())
        val shown = WidgetDay.parse(intent.data?.lastPathSegment)
        val date = WidgetDay.parse(state?.getString("editorDate")) ?: when {
            !event -> today
            shown == null || shown.day != 1 -> return null
            shown == today.first -> today
            else -> shown
        }
        return Request(id, event, date)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        request?.let { outState.putString("editorDate", it.date.key) }
    }

    override fun shouldHandleDeeplinking() = false
    override fun getDartEntrypointFunctionName() = "widgetEditorMain"
    override fun getDartEntrypointArgs(): List<String> = request?.let {
        listOf(if (it.event) "event" else "block", it.date.key)
    }.orEmpty()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.trackstudy/widget_editor")
            .setMethodCallHandler { call, result ->
                if (call.method != "close") result.notImplemented()
                else {
                    result.success(null)
                    finishAndRemoveTask()
                }
            }
    }

    override fun onDestroy() {
        request?.takeIf { it.event }?.let { WidgetUpdates.monthEditor(applicationContext, it.id, false) }
        super.onDestroy()
    }

    companion object {
        private const val ADD_EVENT = "dev.trackstudy.widget.ADD_EVENT"
        private const val ADD_BLOCK = "dev.trackstudy.widget.ADD_BLOCK"

        internal fun launch(context: Context, id: Int, event: Boolean, shown: WidgetDay?): PendingIntent {
            val action = if (event) ADD_EVENT else ADD_BLOCK
            val data = Uri.parse("trackstudy-widget://editor/$id/${shown?.key ?: "today"}")
            val intent = Intent(context, WidgetEditorActivity::class.java)
                .setAction(action)
                .setData(data)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return PendingIntent.getActivity(context, id, intent, PendingIntent.FLAG_IMMUTABLE)
        }
    }
}
