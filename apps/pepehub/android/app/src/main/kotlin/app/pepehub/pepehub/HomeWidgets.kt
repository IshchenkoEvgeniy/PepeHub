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
class AddWidget : HomeWidgetProvider()
class RecentWidget : HomeWidgetProvider()
class MusicWidget : HomeWidgetProvider()
class WeekWidget : HomeWidgetProvider()

object HomeWidgets {
    const val OPEN = "app.pepehub.WIDGET_OPEN"
    const val PRESS = "app.pepehub.WIDGET_PRESS"
    const val DAY = "app.pepehub.WIDGET_DAY"
    const val TARGET = "target"
    const val COMMAND = "command"
    private const val DAY_REQUEST = 46815
    /** Lower than this a widget is one cell high and takes its compact look. */
    private const val ROW_HEIGHT = 124

    val providers: Map<String, Class<out HomeWidgetProvider>> = mapOf(
        "continue" to ContinueWidget::class.java, "player" to PlayerWidget::class.java,
        "goal" to GoalWidget::class.java, "upcoming" to UpcomingWidget::class.java,
        "add" to AddWidget::class.java, "recent" to RecentWidget::class.java,
        "music" to MusicWidget::class.java, "week" to WeekWidget::class.java)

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
        val music = section(context, "music")
        if (music.length() > 0) save(context, mapOf("music" to music.put("playing", false).toString()))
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
        if (listOf("goal", "upcoming", "week").all { ids(context, it).isEmpty() }) return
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
        // Without a size from the launcher: one cell high, as widgets are placed.
        val width = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)?.takeIf { it > 0 } ?: when (kind) { "goal", "add" -> 64; "week" -> 150; else -> 320 }
        val height = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)?.takeIf { it > 0 } ?: 64
        val row = height < ROW_HEIGHT
        val layout = when (kind) {
            "continue" -> if (row) R.layout.widget_continue_row
                else if (width < 220) R.layout.widget_continue_small else R.layout.widget_continue
            "player" -> if (row || width < 250) R.layout.widget_player else R.layout.widget_player_large
            "goal" -> if (width < 110) R.layout.widget_goal_small
                else if (row) R.layout.widget_goal_row else R.layout.widget_goal
            "add" -> R.layout.widget_add
            "recent" -> R.layout.widget_recent
            "music" -> R.layout.widget_music
            "week" -> R.layout.widget_week
            else -> if (row) R.layout.widget_upcoming_compact else R.layout.widget_upcoming
        }
        val canvas = Canvas2(context, RemoteViews(context.packageName, layout), look(context, id), id)
        canvas.tint(R.id.widget_fill, canvas.look.fill)
        when (kind) {
            "continue" -> canvas.drawContinue(row, width)
            "player" -> canvas.drawPlayer(layout == R.layout.widget_player_large, width, height)
            "goal" -> canvas.drawGoal(layout == R.layout.widget_goal_small, layout == R.layout.widget_goal_row, minOf(width, height), now)
            "add" -> canvas.drawAdd(width)
            "recent" -> canvas.drawRecent(width, height)
            "music" -> canvas.drawMusic(width)
            "week" -> canvas.drawWeek(width, height, now)
            else -> canvas.drawUpcoming(row, width, height, now)
        }
        return canvas.views
    }

    /** The newest of the kinds this widget is set to; ISO dates in UTC. */
    fun continueItem(section: JSONObject, source: String): Pair<String, JSONObject>? =
        listOf("book", "audio", "video").filter { source == "all" || source == it }
            .mapNotNull { kind -> section.optJSONObject(kind)?.let { kind to it } }
            .maxByOrNull { it.second.optString("at") }

    private fun Canvas2.drawContinue(row: Boolean, width: Int) {
        val source = settings(context).getString("source:$id", "all")!!
        val found = continueItem(section(context, "continue"), source)
        val item = found?.second
        val kind = found?.first ?: source
        if (!row) text(R.id.widget_kind, when (kind) { "book" -> "Читать дальше"; "audio" -> "Слушать дальше"; "video" -> "Смотреть дальше"; else -> "Продолжить" }, look.accent)
        text(R.id.widget_title, item?.string("title") ?: "Пока нечего продолжать", look.text)
        text(R.id.widget_detail, item?.string("detail") ?: "Откройте книгу, аудио или видео в PepeHub", look.muted)
        val label = item?.string("label").orEmpty()
        text(R.id.widget_label, label, if (row) look.accent else look.muted)
        // Two cells wide there is no room beside the title: the progress goes under it.
        if (row && width < 220 && label.isNotEmpty()) {
            text(R.id.widget_detail, label, look.muted)
            views.setViewVisibility(R.id.widget_label, View.GONE)
        }
        cover(R.id.widget_cover, item?.string("cover"), icon(kind), if (row) 48 else 96, if (row) 72 else 132)
        bar(item?.fraction())
        open(R.id.widget_root, item?.optJSONObject("target"))
    }

    private fun Canvas2.drawPlayer(large: Boolean, width: Int, height: Int) {
        val player = section(context, "player")
        val target = player.optJSONObject("target")
        val playing = player.optBoolean("playing")
        text(R.id.widget_title, if (target == null) "Нет начатой аудиокниги" else player.string("title"), look.text)
        text(R.id.widget_detail, if (target == null) "Выберите её в PepeHub" else player.string("chapter"), look.muted)
        val remaining = player.string("remaining")
        text(R.id.widget_label, if (large) remaining else remaining.replace("Осталось", "Ещё"), look.muted)
        // One cell high there is room for two lines: the time left matters more.
        if (!large && height < 80 && target != null && player.string("remaining").isNotEmpty())
            views.setViewVisibility(R.id.widget_detail, View.GONE)
        cover(R.id.widget_cover, player.string("cover"), R.drawable.ic_widget_audio, 96, 132)
        bar(player.fraction())
        open(R.id.widget_root, target)
        for (view in listOf(R.id.widget_back, R.id.widget_play, R.id.widget_forward, R.id.widget_buttons))
            views.setViewVisibility(view, if (target == null) View.GONE else View.VISIBLE)
        // Narrower, the buttons matter more than the cover; two cells keep only the start.
        if (!large) {
            views.setViewVisibility(R.id.widget_cover_box, if (width < 290) View.GONE else View.VISIBLE)
            if (width < 220) for (view in listOf(R.id.widget_back, R.id.widget_forward)) views.setViewVisibility(view, View.GONE)
        }
        if (large) views.setViewVisibility(R.id.widget_sleep, if (target == null) View.GONE else View.VISIBLE)
        if (target == null) return
        val back = player.optInt("back", 10); val forward = player.optInt("forward", 10)
        if (large || width >= 220) {
            text(R.id.widget_back, "−$back", look.text)
            text(R.id.widget_forward, "+$forward", look.text)
        }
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

    private fun Canvas2.drawGoal(small: Boolean, row: Boolean, side: Int, now: Calendar) {
        val goal = goal(section(context, "goal"), now)
        val fraction = if (goal.goalMinutes <= 0) 0f else (goal.doneMinutes.toFloat() / goal.goalMinutes).coerceIn(0f, 1f)
        views.setImageViewBitmap(R.id.widget_ring_track, ring(1f)); tint(R.id.widget_ring_track, look.line)
        views.setImageViewBitmap(R.id.widget_ring, ring(fraction)); tint(R.id.widget_ring, look.accent)
        text(R.id.widget_title, "${goal.doneMinutes}", look.text)
        text(R.id.widget_detail, if (small) { if (side >= 72) "мин" else "" }
            else if (goal.goalMinutes > 0) "из ${goal.goalMinutes} мин" else "мин", look.muted)
        if (!small) text(R.id.widget_label, if (row) "Серия: ${goal.streak}"
            else if (goal.streak > 0) "${goal.streak} ${days(goal.streak)} подряд" else "Начните серию", look.muted)
        views.setContentDescription(R.id.widget_root, "Сегодня ${goal.doneMinutes} из ${goal.goalMinutes} минут. " +
            "Чтение ${goal.readingMinutes}, аудио ${goal.audioMinutes}. Серия: ${goal.streak} ${days(goal.streak)}")
        open(R.id.widget_root, JSONObject().put("open", "statistics"))
    }

    fun days(n: Int): String = when {
        n % 10 == 1 && n % 100 != 11 -> "день"
        n % 10 in 2..4 && n % 100 !in 12..14 -> "дня"
        else -> "дней"
    }

    private fun Canvas2.drawUpcoming(compact: Boolean, width: Int, height: Int, now: Calendar) {
        if (!compact) text(R.id.widget_kind, "Скоро выйдет", look.accent)
        open(R.id.widget_root, JSONObject().put("open", "upcoming"))
        val today = day(now)
        val all = section(context, "upcoming").optJSONArray("rows")
        val rows = (0 until (all?.length() ?: 0)).mapNotNull { all!!.optJSONObject(it) }.filter { it.optString("date") >= today }
        val count = ((height - if (compact) 8 else 32) / 42).coerceIn(1, 8)
        views.removeAllViews(R.id.widget_rows)
        text(R.id.widget_detail, if (rows.isEmpty()) "Известных дат пока нет. Нажмите, чтобы обновить расписание" else "", look.muted)
        rows.take(count).forEachIndexed { index, row ->
            val line = Canvas2(context, RemoteViews(context.packageName, R.layout.widget_upcoming_row), look, id)
            line.text(R.id.widget_title, row.string("title"), look.text)
            val date = dayLabel(row.optString("date"), now)
            val color = if (row.optString("date") == today) look.accent else look.muted
            // Two cells wide the date goes under the title.
            val narrow = width < 220
            line.text(R.id.widget_detail, if (narrow) "$date · ${row.string("detail")}" else row.string("detail"), if (narrow) color else look.muted)
            line.text(R.id.widget_label, if (narrow) "" else date, color)
            line.cover(R.id.widget_cover, row.string("cover"), R.drawable.ic_widget_video, 28, 38)
            line.open(R.id.widget_row, row.optJSONObject("target"), index + 1)
            views.addView(R.id.widget_rows, line.views)
        }
    }

    private fun Canvas2.drawAdd(width: Int) {
        val wide = width >= 110
        views.setViewVisibility(R.id.widget_text_box, if (wide) View.VISIBLE else View.GONE)
        if (wide) { text(R.id.widget_title, "Записать", look.text); text(R.id.widget_detail, "Рекомендации", look.muted) }
        tint(R.id.widget_play_fill, look.accent); tint(R.id.widget_play_icon, look.onAccent)
        views.setContentDescription(R.id.widget_root, "Записать в «Рекомендации»")
        open(R.id.widget_root, JSONObject().put("open", "recommendation"))
    }

    private fun Canvas2.drawRecent(width: Int, height: Int) {
        open(R.id.widget_root, null)
        val all = section(context, "recent").optJSONArray("rows")
        // As many covers as fit beside each other at this height, a page being 2:3.
        val step = ((height - 12) * 0.667f + 8).coerceIn(46f, 110f)
        val count = ((width - 16) / step).toInt().coerceIn(2, 6)
        val items = (0 until (all?.length() ?: 0)).mapNotNull { all!!.optJSONObject(it) }.take(count)
        views.removeAllViews(R.id.widget_rows)
        text(R.id.widget_detail, if (items.isEmpty()) "Здесь появятся начатые книги и аудиокниги" else "", look.muted)
        items.forEachIndexed { index, item ->
            val audio = item.optString("kind") == "audio"
            val cell = Canvas2(context, RemoteViews(context.packageName, R.layout.widget_recent_item), look, id)
            val covered = cell.cover(R.id.widget_cover, item.string("cover"), if (audio) R.drawable.ic_widget_audio else R.drawable.ic_widget_book, 72, 108)
            cell.views.setViewVisibility(R.id.widget_text_box, if (covered) View.GONE else View.VISIBLE)
            cell.text(R.id.widget_title, item.string("title"), look.text)
            cell.views.setViewVisibility(R.id.widget_kind, if (covered && audio) View.VISIBLE else View.GONE)
            cell.tint(R.id.widget_play_fill, look.accent); cell.tint(R.id.widget_play_icon, look.onAccent)
            cell.views.setContentDescription(R.id.widget_row, (if (audio) "Аудиокнига: " else "Книга: ") + item.string("title"))
            cell.open(R.id.widget_row, item.optJSONObject("target"), index + 1)
            views.addView(R.id.widget_rows, cell.views)
        }
    }

    private fun Canvas2.drawMusic(width: Int) {
        val music = section(context, "music")
        val target = music.optJSONObject("target")
        val playing = music.optBoolean("playing")
        text(R.id.widget_title, if (target == null) "Музыка ещё не играла" else music.string("title"), look.text)
        text(R.id.widget_detail, if (target == null) "Включите её в PepeHub" else music.string("artist"), look.muted)
        cover(R.id.widget_cover, music.string("cover"), R.drawable.ic_widget_music, 48, 48)
        views.setViewVisibility(R.id.widget_cover_box, if (width < 290) View.GONE else View.VISIBLE)
        open(R.id.widget_root, target ?: JSONObject().put("open", "music"))
        views.setViewVisibility(R.id.widget_play, if (target == null) View.GONE else View.VISIBLE)
        for (view in listOf(R.id.widget_back, R.id.widget_forward))
            views.setViewVisibility(view, if (target == null || width < 220) View.GONE else View.VISIBLE)
        if (target == null) return
        tint(R.id.widget_back, look.text); tint(R.id.widget_forward, look.text)
        tint(R.id.widget_play_fill, look.accent)
        views.setImageViewResource(R.id.widget_play_icon, if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        tint(R.id.widget_play_icon, look.onAccent)
        views.setContentDescription(R.id.widget_back, "Предыдущая песня")
        views.setContentDescription(R.id.widget_play, if (playing) "Пауза" else "Слушать")
        views.setContentDescription(R.id.widget_forward, "Следующая песня")
        press(R.id.widget_back, "music-previous", playing, 1)
        press(R.id.widget_play, "music-play", playing, 2)
        press(R.id.widget_forward, "music-next", playing, 3)
    }

    /** Minutes of the seven days ending [now]; days the app has not saved are empty. */
    fun week(section: JSONObject, now: Calendar): List<Pair<Calendar, Int>> {
        val days = section.optJSONObject("days") ?: JSONObject()
        return (6 downTo 0).map { back ->
            val at = (now.clone() as Calendar).apply { add(Calendar.DAY_OF_YEAR, -back) }
            at to (days.optLong(day(at)) / 60000).toInt()
        }
    }

    private fun Canvas2.drawWeek(width: Int, height: Int, now: Calendar) {
        val days = week(section(context, "week"), now)
        val total = days.sumOf { it.second }
        val time = if (total >= 60) "${total / 60} ч ${total % 60} мин" else "$total мин"
        // One low cell is for the columns alone.
        text(R.id.widget_title, if (height >= 76) "$time за неделю" else "", look.text)
        val minutes = days.map { it.second }
        val barsHeight = (height - if (height >= 76) 44 else 26).coerceAtLeast(16)
        views.setImageViewBitmap(R.id.widget_bar_track, columns(minutes, width - 20, barsHeight, false)); tint(R.id.widget_bar_track, look.muted)
        views.setImageViewBitmap(R.id.widget_bar, columns(minutes, width - 20, barsHeight, true)); tint(R.id.widget_bar, look.accent)
        views.removeAllViews(R.id.widget_rows)
        val names = listOf("вс", "пн", "вт", "ср", "чт", "пт", "сб")
        days.forEachIndexed { index, (at, _) ->
            val label = Canvas2(context, RemoteViews(context.packageName, R.layout.widget_week_day), look, id)
            label.text(R.id.widget_label, names[at.get(Calendar.DAY_OF_WEEK) - 1], if (index == 6) look.accent else look.muted)
            views.addView(R.id.widget_rows, label.views)
        }
        views.setContentDescription(R.id.widget_root, "За семь дней $time. " +
            days.joinToString { (at, value) -> "${names[at.get(Calendar.DAY_OF_WEEK) - 1]} $value" })
        open(R.id.widget_root, JSONObject().put("open", "statistics"))
    }

    /** Columns of the week: the last one, today, or the six before it. */
    private fun columns(minutes: List<Int>, widthDp: Int, heightDp: Int, today: Boolean): Bitmap {
        val w = widthDp * 2; val h = heightDp * 2
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap); val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        val step = w / 7f; val column = minOf(step * 0.6f, 40f); val top = maxOf(1, minutes.max())
        minutes.forEachIndexed { index, value ->
            if ((index == 6) != today) return@forEachIndexed
            // A day without reading keeps a thin foot, so the days can be counted.
            val tall = maxOf(4f, h * value.toFloat() / top); val left = step * index + (step - column) / 2
            val round = minOf(6f, tall / 2)
            canvas.drawRoundRect(RectF(left, h - tall, left + column, h.toFloat()), round, round, paint)
        }
        return bitmap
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

    private fun Canvas2.cover(view: Int, source: String?, icon: Int, widthDp: Int, heightDp: Int): Boolean {
        val density = context.resources.displayMetrics.density.coerceAtMost(3f)
        val image = if (source.isNullOrEmpty()) null
            else runCatching { coverBitmap(context, source, (widthDp * density).toInt(), (heightDp * density).toInt(), 6 * density) }.getOrNull()
        views.setViewVisibility(view, if (image == null) View.GONE else View.VISIBLE)
        views.setViewVisibility(R.id.widget_cover_icon, if (image == null) View.VISIBLE else View.GONE)
        if (image != null) views.setImageViewBitmap(view, image)
        else { views.setImageViewResource(R.id.widget_cover_icon, icon); tint(R.id.widget_cover_icon, look.muted) }
        return image != null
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
