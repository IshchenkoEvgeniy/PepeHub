package app.pepehub.pepehub

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale

/**
 * Home screen widgets. The app saves small ready-made sections (see
 * home_widget_data.dart); the widgets are drawn from them without the app.
 */
abstract class HomeWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        HomeWidgets.update(context)
    }
    override fun onEnabled(context: Context) { HomeWidgetChannel.placed() }
    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        HomeWidgets.update(context)
    }
    override fun onDeleted(context: Context, ids: IntArray) {
        val edit = HomeWidgets.settings(context).edit()
        for (id in ids) edit.remove("source:$id").remove("theme:$id")
        edit.apply()
    }
}
class ContinueWidget : HomeWidgetProvider()
class PlayerWidget : HomeWidgetProvider()
class GoalWidget : HomeWidgetProvider()
class UpcomingWidget : HomeWidgetProvider()

object HomeWidgets {
    const val OPEN = "app.pepehub.WIDGET_OPEN"
    const val PRESS = "app.pepehub.WIDGET_PRESS"
    const val DAY = "app.pepehub.WIDGET_DAY"
    const val TARGET = "target"
    const val COMMAND = "command"
    private const val DAY_REQUEST = 46815

    val providers: Map<String, Class<out HomeWidgetProvider>> = mapOf(
        "continue" to ContinueWidget::class.java, "player" to PlayerWidget::class.java,
        "goal" to GoalWidget::class.java, "upcoming" to UpcomingWidget::class.java)

    fun settings(context: Context) = context.getSharedPreferences("home-widget-settings-v1", Context.MODE_PRIVATE)
    private fun data(context: Context) = context.getSharedPreferences("home-widgets-v1", Context.MODE_PRIVATE)

    fun save(context: Context, sections: Map<String, String>) {
        val edit = data(context).edit()
        for ((name, value) in sections) { JSONObject(value); edit.putString(name, value) }
        edit.apply()
    }
    fun section(context: Context, name: String): JSONObject =
        runCatching { JSONObject(data(context).getString(name, "{}")!!) }.getOrDefault(JSONObject())

    fun stopped(context: Context) {
        val player = section(context, "player")
        if (player.length() == 0) return
        player.put("playing", false).put("sleeping", false).put("sleep", "Таймер сна")
        save(context, mapOf("player" to player.toString()))
    }

    private fun ids(context: Context, kind: String): IntArray =
        AppWidgetManager.getInstance(context)?.getAppWidgetIds(ComponentName(context, providers.getValue(kind))) ?: IntArray(0)
    fun placed(context: Context): List<String> = providers.keys.filter { ids(context, it).isNotEmpty() }

    fun update(context: Context, now: Calendar = Calendar.getInstance()) {
        val manager = AppWidgetManager.getInstance(context) ?: return
        for (kind in providers.keys) for (id in ids(context, kind)) {
            manager.updateAppWidget(id, render(context, kind, id, manager.getAppWidgetOptions(id), now))
        }
        scheduleDay(context, now)
    }

    /** One quiet alarm after midnight: a new goal, «сегодня» and «завтра». */
    private fun scheduleDay(context: Context, now: Calendar) {
        val alarm = context.getSystemService(AlarmManager::class.java) ?: return
        val operation = PendingIntent.getBroadcast(context, DAY_REQUEST,
            Intent(context, HomeWidgetReceiver::class.java).setAction(DAY),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        alarm.cancel(operation)
        if (ids(context, "goal").isEmpty() && ids(context, "upcoming").isEmpty()) return
        val next = (now.clone() as Calendar).apply {
            add(Calendar.DAY_OF_YEAR, 1)
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 30); set(Calendar.MILLISECOND, 0)
        }
        alarm.set(AlarmManager.RTC, next.timeInMillis, operation)
    }

    fun openIntent(context: Context, target: JSONObject?): Intent =
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).apply {
            if (target != null) { action = OPEN; putExtra(TARGET, target.toString()) }
            else { action = Intent.ACTION_MAIN; addCategory(Intent.CATEGORY_LAUNCHER) }
        }

    // Drawing.

    private class Pair2(val light: Int, val dark: Int)
    private class Look(private val light: JSONObject, private val dark: JSONObject) {
        private fun read(from: JSONObject, name: String, fallback: Long) = from.optLong(name, fallback).toInt()
        val fill = Pair2(read(light, "fill", 0xfffffbf4), read(dark, "fill", 0xff1e1e1e))
        val line = Pair2(read(light, "line", 0xffc9bba3), read(dark, "line", 0xff444444))
        val text = Pair2(read(light, "text", 0xff2a2118), read(dark, "text", 0xffffffff))
        val muted = Pair2(read(light, "muted", 0xff6f604f), read(dark, "muted", 0xffa0a0a0))
        val accent = Pair2(read(light, "accent", 0xffa8481f), read(dark, "accent", 0xff2f6fed))
        val onAccent = Pair2(read(light, "onAccent", 0xffffffff), read(dark, "onAccent", 0xffffffff))
    }

    private fun look(context: Context, id: Int): Look {
        if (settings(context).getString("theme:$id", "app") == "app") {
            val theme = section(context, "theme")
            return Look(theme.optJSONObject("light") ?: JSONObject(), theme.optJSONObject("dark") ?: JSONObject())
        }
        if (Build.VERSION.SDK_INT < 31) return Look(JSONObject(), JSONObject())
        fun color(res: Int) = context.getColor(res).toLong() and 0xffffffffL
        fun colors(fill: Int, line: Int, text: Int, muted: Int, accent: Int, onAccent: Int) = JSONObject()
            .put("fill", color(fill)).put("line", color(line)).put("text", color(text))
            .put("muted", color(muted)).put("accent", color(accent)).put("onAccent", color(onAccent))
        return Look(
            colors(android.R.color.system_neutral1_50, android.R.color.system_neutral2_200, android.R.color.system_neutral1_900,
                android.R.color.system_neutral2_600, android.R.color.system_accent1_600, android.R.color.system_accent1_0),
            colors(android.R.color.system_neutral1_900, android.R.color.system_neutral2_700, android.R.color.system_neutral1_50,
                android.R.color.system_neutral2_300, android.R.color.system_accent1_200, android.R.color.system_accent1_800))
    }

    /** Android 12 switches the colours with the night mode by itself. */
    private fun RemoteViews.color(context: Context, view: Int, method: String, value: Pair2) {
        if (Build.VERSION.SDK_INT >= 31) setColorInt(view, method, value.light, value.dark)
        else {
            val night = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
            setInt(view, method, if (night) value.dark else value.light)
        }
    }
    private class Canvas2(val context: Context, val views: RemoteViews, val look: Look, val id: Int)
    private fun Canvas2.tint(view: Int, value: Pair2) = views.color(context, view, "setColorFilter", value)
    private fun Canvas2.text(view: Int, value: String, color: Pair2, hideEmpty: Boolean = true) {
        views.setTextViewText(view, value)
        views.color(context, view, "setTextColor", color)
        views.setViewVisibility(view, if (hideEmpty && value.isEmpty()) View.GONE else View.VISIBLE)
    }
    private fun Canvas2.open(view: Int, target: JSONObject?, slot: Int = 0) = views.setOnClickPendingIntent(view,
        PendingIntent.getActivity(context, id * 16 + slot, openIntent(context, target),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))

    fun render(context: Context, kind: String, id: Int, options: Bundle?, now: Calendar): RemoteViews {
        val width = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0) ?: 0
        val height = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0) ?: 0
        val layout = when (kind) {
            "continue" -> if (width in 1..219) R.layout.widget_continue_small else R.layout.widget_continue
            "player" -> if (height in 1..123) R.layout.widget_player else R.layout.widget_player_large
            "goal" -> R.layout.widget_goal
            else -> R.layout.widget_upcoming
        }
        val canvas = Canvas2(context, RemoteViews(context.packageName, layout), look(context, id), id)
        canvas.tint(R.id.widget_fill, canvas.look.fill)
        when (kind) {
            "continue" -> canvas.drawContinue()
            "player" -> canvas.drawPlayer(layout == R.layout.widget_player_large, height)
            "goal" -> canvas.drawGoal(now)
            else -> canvas.drawUpcoming(height, now)
        }
        return canvas.views
    }

    /** The newest of the kinds this widget is set to; ISO dates in UTC. */
    fun continueItem(section: JSONObject, source: String): Pair<String, JSONObject>? =
        listOf("book", "audio", "video").filter { source == "all" || source == it }
            .mapNotNull { kind -> section.optJSONObject(kind)?.let { kind to it } }
            .maxByOrNull { it.second.optString("at") }

    private fun Canvas2.drawContinue() {
        val source = settings(context).getString("source:$id", "all")!!
        val found = continueItem(section(context, "continue"), source)
        val item = found?.second
        val kind = found?.first ?: source
        text(R.id.widget_kind, when (kind) { "book" -> "Читать дальше"; "audio" -> "Слушать дальше"; "video" -> "Смотреть дальше"; else -> "Продолжить" }, look.accent)
        text(R.id.widget_title, item?.string("title") ?: "Пока нечего продолжать", look.text)
        text(R.id.widget_detail, item?.string("detail") ?: "Откройте книгу, аудио или видео в PepeHub", look.muted)
        text(R.id.widget_label, item?.string("label").orEmpty(), look.muted)
        cover(R.id.widget_cover, item?.string("cover"), icon(kind), 96, 132)
        bar(item?.fraction())
        open(R.id.widget_root, item?.optJSONObject("target"))
    }

    private fun Canvas2.drawPlayer(large: Boolean, height: Int) {
        val player = section(context, "player")
        val target = player.optJSONObject("target")
        val playing = player.optBoolean("playing")
        text(R.id.widget_title, if (target == null) "Нет начатой аудиокниги" else player.string("title"), look.text)
        text(R.id.widget_detail, if (target == null) "Выберите её в PepeHub" else player.string("chapter"), look.muted)
        text(R.id.widget_label, player.string("remaining"), look.muted)
        // One cell high there is room for two lines: the time left matters more.
        if (!large && height in 1..79 && target != null && player.string("remaining").isNotEmpty())
            views.setViewVisibility(R.id.widget_detail, View.GONE)
        cover(R.id.widget_cover, player.string("cover"), R.drawable.ic_widget_audio, 96, 132)
        bar(player.fraction())
        open(R.id.widget_root, target)
        for (view in listOf(R.id.widget_back, R.id.widget_play, R.id.widget_forward, R.id.widget_buttons))
            views.setViewVisibility(view, if (target == null) View.GONE else View.VISIBLE)
        if (large) views.setViewVisibility(R.id.widget_sleep, if (target == null) View.GONE else View.VISIBLE)
        if (target == null) return
        val back = player.optInt("back", 10); val forward = player.optInt("forward", 10)
        text(R.id.widget_back, "−$back", look.text)
        text(R.id.widget_forward, "+$forward", look.text)
        views.setContentDescription(R.id.widget_back, "Назад на $back секунд")
        views.setContentDescription(R.id.widget_forward, "Вперёд на $forward секунд")
        tint(R.id.widget_play_fill, look.accent)
        views.setImageViewResource(R.id.widget_play_icon, if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        tint(R.id.widget_play_icon, look.onAccent)
        views.setContentDescription(R.id.widget_play, if (playing) "Пауза" else "Слушать")
        press(R.id.widget_back, "back", playing, 1)
        press(R.id.widget_play, "play", playing, 2)
        press(R.id.widget_forward, "forward", playing, 3)
        if (large) {
            text(R.id.widget_sleep, player.string("sleep").ifEmpty { "Таймер сна" }, if (player.optBoolean("sleeping")) look.accent else look.muted)
            press(R.id.widget_sleep, "sleep", playing, 4)
        }
    }

    private fun Canvas2.press(view: Int, command: String, playing: Boolean, slot: Int) {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        // While playing the app is surely alive and a broadcast is enough.
        views.setOnClickPendingIntent(view, if (playing) PendingIntent.getBroadcast(context, id * 16 + slot,
            Intent(context, HomeWidgetReceiver::class.java).setAction(PRESS).putExtra(COMMAND, command), flags)
        else PendingIntent.getActivity(context, id * 16 + slot,
            Intent(context, HomeWidgetActionActivity::class.java).setAction(PRESS).putExtra(COMMAND, command)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION), flags))
    }

    class Goal(val doneMinutes: Int, val goalMinutes: Int, val readingMinutes: Int, val audioMinutes: Int, val streak: Int)

    /** What the saved day means [now]: a new day starts from zero, a missed one ends the streak. */
    fun goal(section: JSONObject, now: Calendar): Goal {
        val yesterday = (now.clone() as Calendar).apply { add(Calendar.DAY_OF_YEAR, -1) }
        val saved = section.optString("day")
        val today = saved == day(now)
        val reading = if (today) section.optLong("readingMs") else 0
        val audio = if (today) section.optLong("audioMs") else 0
        val kept = today || saved == day(yesterday) && section.optBoolean("activeToday")
        return Goal(((reading + audio) / 60000).toInt(), section.optInt("readingGoal", 30) + section.optInt("audioGoal", 30),
            (reading / 60000).toInt(), (audio / 60000).toInt(), if (kept) section.optInt("streak") else 0)
    }

    private fun Canvas2.drawGoal(now: Calendar) {
        val goal = goal(section(context, "goal"), now)
        val fraction = if (goal.goalMinutes <= 0) 0f else (goal.doneMinutes.toFloat() / goal.goalMinutes).coerceIn(0f, 1f)
        views.setImageViewBitmap(R.id.widget_ring_track, ring(1f)); tint(R.id.widget_ring_track, look.line)
        views.setImageViewBitmap(R.id.widget_ring, ring(fraction)); tint(R.id.widget_ring, look.accent)
        text(R.id.widget_title, "${goal.doneMinutes}", look.text)
        text(R.id.widget_detail, if (goal.goalMinutes > 0) "из ${goal.goalMinutes} мин" else "мин", look.muted)
        text(R.id.widget_label, if (goal.streak > 0) "${goal.streak} ${days(goal.streak)} подряд" else "Начните серию", look.muted)
        views.setContentDescription(R.id.widget_root, "Сегодня ${goal.doneMinutes} из ${goal.goalMinutes} минут. " +
            "Чтение ${goal.readingMinutes}, аудио ${goal.audioMinutes}. Серия: ${goal.streak} ${days(goal.streak)}")
        open(R.id.widget_root, JSONObject().put("open", "statistics"))
    }

    fun days(n: Int): String = when {
        n % 10 == 1 && n % 100 != 11 -> "день"
        n % 10 in 2..4 && n % 100 !in 12..14 -> "дня"
        else -> "дней"
    }

    private fun Canvas2.drawUpcoming(height: Int, now: Calendar) {
        text(R.id.widget_kind, "Скоро выйдет", look.accent)
        open(R.id.widget_root, JSONObject().put("open", "upcoming"))
        val today = day(now)
        val all = section(context, "upcoming").optJSONArray("rows")
        val rows = (0 until (all?.length() ?: 0)).mapNotNull { all!!.optJSONObject(it) }.filter { it.optString("date") >= today }
        val count = if (height <= 0) 2 else ((height - 44) / 46).coerceIn(1, 8)
        views.removeAllViews(R.id.widget_rows)
        text(R.id.widget_detail, if (rows.isEmpty()) "Известных дат пока нет. Нажмите, чтобы обновить расписание" else "", look.muted)
        rows.take(count).forEachIndexed { index, row ->
            val line = Canvas2(context, RemoteViews(context.packageName, R.layout.widget_upcoming_row), look, id)
            line.text(R.id.widget_title, row.string("title"), look.text)
            line.text(R.id.widget_detail, row.string("detail"), look.muted)
            line.text(R.id.widget_label, dayLabel(row.optString("date"), now), if (row.optString("date") == today) look.accent else look.muted)
            line.cover(R.id.widget_cover, row.string("cover"), R.drawable.ic_widget_video, 28, 40)
            line.open(R.id.widget_row, row.optJSONObject("target"), index + 1)
            views.addView(R.id.widget_rows, line.views)
        }
    }

    private fun day(at: Calendar) = String.format(Locale.ROOT, "%04d-%02d-%02d",
        at.get(Calendar.YEAR), at.get(Calendar.MONTH) + 1, at.get(Calendar.DAY_OF_MONTH))

    fun dayLabel(date: String, now: Calendar): String {
        if (date == day(now)) return "Сегодня"
        if (date == day((now.clone() as Calendar).apply { add(Calendar.DAY_OF_YEAR, 1) })) return "Завтра"
        val parsed = runCatching { SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).parse(date) }.getOrNull() ?: return date
        val at = Calendar.getInstance().apply { time = parsed }
        val month = listOf("янв", "фев", "мар", "апр", "мая", "июн", "июл", "авг", "сен", "окт", "ноя", "дек")[at.get(Calendar.MONTH)]
        return "${at.get(Calendar.DAY_OF_MONTH)} $month" +
            if (at.get(Calendar.YEAR) != now.get(Calendar.YEAR)) " ${at.get(Calendar.YEAR)}" else ""
    }

    private fun JSONObject.string(name: String) = if (isNull(name)) "" else optString(name)
    private fun JSONObject.fraction(): Float? = if (isNull("fraction")) null else optDouble("fraction", 0.0).toFloat().coerceIn(0f, 1f)
    private fun icon(kind: String) = when (kind) {
        "audio" -> R.drawable.ic_widget_audio
        "video" -> R.drawable.ic_widget_video
        else -> R.drawable.ic_widget_book
    }

    private fun Canvas2.bar(fraction: Float?) {
        views.setViewVisibility(R.id.widget_bar_box, if (fraction == null) View.GONE else View.VISIBLE)
        if (fraction == null) return
        views.setImageViewBitmap(R.id.widget_bar_track, barBitmap(1f)); tint(R.id.widget_bar_track, look.line)
        views.setImageViewBitmap(R.id.widget_bar, barBitmap(fraction)); tint(R.id.widget_bar, look.accent)
    }

    // White shapes: the widget colours them, so night mode needs no redraw.
    private fun barBitmap(fraction: Float): Bitmap {
        val bitmap = Bitmap.createBitmap(400, 8, Bitmap.Config.ARGB_8888)
        if (fraction > 0) Canvas(bitmap).drawRect(0f, 0f, 400 * fraction, 8f, Paint().apply { color = Color.WHITE })
        return bitmap
    }
    private fun ring(fraction: Float): Bitmap {
        val size = 320; val stroke = 26f
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = stroke; strokeCap = Paint.Cap.ROUND
        }
        val box = RectF(stroke / 2, stroke / 2, size - stroke / 2, size - stroke / 2)
        if (fraction > 0) Canvas(bitmap).drawArc(box, -90f, 360 * fraction, false, paint)
        return bitmap
    }

    private fun Canvas2.cover(view: Int, source: String?, icon: Int, widthDp: Int, heightDp: Int) {
        val density = context.resources.displayMetrics.density.coerceAtMost(3f)
        val image = if (source.isNullOrEmpty()) null
            else runCatching { coverBitmap(context, source, (widthDp * density).toInt(), (heightDp * density).toInt(), 6 * density) }.getOrNull()
        views.setViewVisibility(view, if (image == null) View.GONE else View.VISIBLE)
        views.setViewVisibility(R.id.widget_cover_icon, if (image == null) View.VISIBLE else View.GONE)
        if (image != null) views.setImageViewBitmap(view, image)
        else { views.setImageViewResource(R.id.widget_cover_icon, icon); tint(R.id.widget_cover_icon, look.muted) }
    }

    /** Decoded small, cropped to between a book page and a square, with round corners. */
    fun coverBitmap(context: Context, source: String, width: Int, height: Int, radius: Float): Bitmap? {
        fun <T> read(block: (java.io.InputStream) -> T): T? =
            (if (source.startsWith("content:")) context.contentResolver.openInputStream(Uri.parse(source)) else java.io.File(source).inputStream())?.use(block)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        read { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= width && bounds.outHeight / (sample * 2) >= width) sample *= 2
        val decoded = read { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample }) } ?: return null
        val ratio = (decoded.width.toFloat() / decoded.height).coerceIn(0.62f, 1f)
        var w = width.toFloat(); var h = w / ratio
        if (h > height) { h = height.toFloat(); w = h * ratio }
        val scale = maxOf(w / decoded.width, h / decoded.height)
        val result = Bitmap.createBitmap(w.toInt().coerceAtLeast(1), h.toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        paint.shader = BitmapShader(decoded, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
            setLocalMatrix(Matrix().apply {
                setScale(scale, scale); postTranslate((w - decoded.width * scale) / 2, (h - decoded.height * scale) / 2)
            })
        }
        Canvas(result).drawRoundRect(RectF(0f, 0f, result.width.toFloat(), result.height.toFloat()), radius, radius, paint)
        return result
    }
}
