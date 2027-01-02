package app.pepehub.pepehub

import android.app.AlarmManager
import android.app.Application
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.util.Calendar

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w411dp-h891dp-xhdpi")
class HomeWidgetsTest {
    private val context: Application get() = RuntimeEnvironment.getApplication()
    private fun at(day: Int, month: Int = Calendar.DECEMBER) = Calendar.getInstance().apply { clear(); set(2026, month, day, 9, 0) }

    private val dusk = """{"fill":4279771962,"line":4282010222,"text":4293849333,"muted":4288653759,"accent":4294091627,"onAccent":4279898632}"""
    private fun fill(playing: Boolean = false) = HomeWidgets.save(context, mapOf(
        "theme" to """{"light":$dusk,"dark":$dusk}""",
        "continue" to """{"book":{"target":{"open":"book","id":"b","hash":"h"},"title":"Трудно быть богом","detail":"Глава 5. Ночь в городе","fraction":0.43,"label":"43%","cover":"${sampleCover()}","at":"2026-12-22T08:00:00.000Z"},
            "audio":{"target":{"open":"audio","id":"a"},"title":"Пикник на обочине","detail":"Часть 2","fraction":null,"label":"","at":"2026-12-21T08:00:00.000Z"}}""",
        "player" to """{"target":{"open":"audio","id":"a"},"title":"Пикник на обочине","chapter":"Часть 2","remaining":"Осталось 3 ч 12 мин","fraction":0.6,"playing":$playing,"back":10,"forward":30,"sleep":"Сон в 23:40","sleeping":true}""",
        "recent" to """{"rows":[${(1..6).joinToString(",") { """{"target":{"open":"book","id":"$it","hash":"h"},"kind":"${if (it % 2 == 0) "audio" else "book"}","title":"Трудно быть богом $it","cover":${if (it == 3) "null" else "\"${sampleCover()}\""}}""" }}]}""",
        "music" to """{"target":{"open":"music"},"title":"Группа крови","artist":"Кино","playing":$playing}""",
        "week" to """{"days":{"2026-12-16":1500000,"2026-12-18":4200000,"2026-12-20":2400000,"2026-12-21":600000,"2026-12-22":3000000}}""",
        "goal" to """{"day":"2026-12-22","readingMs":900000,"audioMs":600000,"readingGoal":20,"audioGoal":20,"streak":5,"activeToday":true}""",
        "upcoming" to """{"rows":[{"target":{"open":"upcoming","id":"x"},"date":"2026-12-22","title":"Декстер: Воскрешение","detail":"S2E9"},
            {"target":{"open":"upcoming","id":"y"},"date":"2026-12-23","title":"Аниме","detail":"Серии 1–2"},
            {"target":{"open":"upcoming","id":"z"},"date":"2027-01-14","title":"Фильм","detail":"Фильм"}]}"""))

    private fun sampleCover(): String = File(context.cacheDir, "cover.png").apply {
        val art = Bitmap.createBitmap(300, 460, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff527d69.toInt()) }
        outputStream().use { art.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }.invariantSeparatorsPath

    private fun show(kind: String, width: Int, height: Int, now: Calendar = at(22)): View {
        val options = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, width); putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, height)
        }
        val view = HomeWidgets.render(context, kind, 7, options, now).apply(context, FrameLayout(context))
        val scale = context.resources.displayMetrics.density
        val w = (width * scale).toInt(); val h = (height * scale).toInt()
        view.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, w, h)
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bitmap))
        // Pictures for a look at the layout: apps/pepehub/build/widget-previews.
        val folder = File("../../build/widget-previews").apply { mkdirs() }
        File(folder, "$kind-${width}x$height.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        return view
    }
    private fun View.label(id: Int) = findViewById<TextView>(id).text.toString()

    @Test fun continueShowsTheNewestKindOrTheChosenOne() {
        fill()
        assertEquals("Трудно быть богом", show("continue", 320, 130).label(R.id.widget_title))
        HomeWidgets.settings(context).edit().putString("source:7", "audio").apply()
        val audio = show("continue", 150, 170)
        assertEquals("Пикник на обочине", audio.label(R.id.widget_title))
        assertEquals("no known length, no bar", View.GONE, audio.findViewById<View>(R.id.widget_bar_box).visibility)
        HomeWidgets.settings(context).edit().putString("source:7", "video").apply()
        assertEquals("Пока нечего продолжать", show("continue", 320, 129).label(R.id.widget_title))
    }

    @Test fun playerFitsBothHeights() {
        fill(playing = true)
        val large = show("player", 320, 130)
        assertEquals("Осталось 3 ч 12 мин", large.label(R.id.widget_label))
        assertEquals("+30", large.label(R.id.widget_forward))
        assertEquals("Сон в 23:40", large.label(R.id.widget_sleep))
        assertEquals("Пауза", large.findViewById<View>(R.id.widget_play).contentDescription)
        val small = show("player", 320, 64)
        assertNull(small.findViewById<View>(R.id.widget_sleep))
        assertEquals(View.GONE, small.findViewById<View>(R.id.widget_detail).visibility)
        // Nothing is cut off at the bottom in either height.
        for (view in listOf(large, small)) {
            val button = view.findViewById<View>(R.id.widget_play)
            assertTrue(button.bottom <= (button.parent as View).height)
            val bar = view.findViewById<View>(R.id.widget_bar_box)
            assertTrue(bar.bottom <= (bar.parent as View).height)
        }
    }

    /** Every shown text and button lies inside its parent, down to the root. */
    private fun assertFits(view: View, name: String) {
        if (view.visibility != View.VISIBLE) return
        (view.parent as? View)?.let {
            assertTrue("$name: ${view.javaClass.simpleName} is cut off", view.top >= 0 && view.bottom <= it.height && view.right <= it.width)
        }
        if (view is android.view.ViewGroup) for (i in 0 until view.childCount) assertFits(view.getChildAt(i), name)
    }

    @Test fun oneCellHighEverythingFits() {
        fill(playing = true)
        for (height in listOf(56, 64, 84, 110)) for (width in listOf(130, 150, 240, 320)) for (kind in HomeWidgets.providers.keys)
            assertFits(show(kind, width, height), "$kind ${width}x$height")
        for (side in listOf(56, 64, 90)) for (kind in listOf("goal", "add")) assertFits(show(kind, side, side), "$kind $side")
    }

    @Test fun compactWidgetsKeepWhatMatters() {
        fill(playing = true)
        val wide = show("continue", 320, 64)
        assertEquals("43%", wide.label(R.id.widget_label))
        assertEquals("Глава 5. Ночь в городе", wide.label(R.id.widget_detail))
        assertEquals("43%", show("continue", 150, 64).label(R.id.widget_detail))
        val player = show("player", 150, 64)
        assertEquals("Пикник на обочине", player.label(R.id.widget_title))
        assertEquals(View.VISIBLE, player.findViewById<View>(R.id.widget_play).visibility)
        assertEquals(View.GONE, player.findViewById<View>(R.id.widget_back).visibility)
        assertEquals("25", show("goal", 64, 64).label(R.id.widget_title))
        assertEquals("из 40 мин", show("goal", 150, 64).label(R.id.widget_detail))
        assertEquals("Серия: 5", show("goal", 150, 64).label(R.id.widget_label))
        assertEquals("Ещё 3 ч 12 мин", show("player", 320, 64).label(R.id.widget_label))
        val rows = show("upcoming", 320, 64).findViewById<LinearLayout>(R.id.widget_rows)
        assertEquals(1, rows.childCount)
        val narrow = show("upcoming", 150, 64).findViewById<LinearLayout>(R.id.widget_rows)
        assertEquals("Сегодня · S2E9", narrow.getChildAt(0).label(R.id.widget_detail))
    }

    @Test fun recentShowsAsManyCoversAsFit() {
        fill()
        fun rows(width: Int, height: Int) = show("recent", width, height).findViewById<LinearLayout>(R.id.widget_rows)
        assertEquals(6, rows(320, 64).childCount)
        assertEquals(4, rows(320, 110).childCount)
        val two = rows(130, 84)
        assertEquals(2, two.childCount)
        assertEquals("Книга: Трудно быть богом 1", two.getChildAt(0).contentDescription)
        assertEquals("audio is marked", View.VISIBLE, two.getChildAt(1).findViewById<View>(R.id.widget_kind).visibility)
    }

    @Test fun weekMovesOnWithTheDays() {
        fill()
        val section = HomeWidgets.section(context, "week")
        assertEquals(listOf(25, 0, 70, 0, 40, 10, 50), HomeWidgets.week(section, at(22)).map { it.second })
        assertEquals(listOf(0, 70, 0, 40, 10, 50, 0), HomeWidgets.week(section, at(23)).map { it.second })
        assertEquals("3 ч 15 мин за неделю", show("week", 150, 84).label(R.id.widget_title))
    }

    @Test fun musicButtonsStartTheAppWithTheMusic() {
        fill(playing = true)
        val view = show("music", 320, 64)
        assertEquals("Группа крови", view.label(R.id.widget_title))
        assertEquals("Пауза", view.findViewById<View>(R.id.widget_play).contentDescription)
        assertEquals(View.GONE, show("music", 150, 64).findViewById<View>(R.id.widget_forward).visibility)
        HomeWidgets.stopped(context)
        assertFalse(HomeWidgets.section(context, "music").getBoolean("playing"))
        Robolectric.buildActivity(HomeWidgetActionActivity::class.java, Intent(HomeWidgets.PRESS).putExtra(HomeWidgets.COMMAND, "music-play")).create()
        val target = JSONObject(shadowOf(context).nextStartedActivity.getStringExtra(HomeWidgets.TARGET)!!)
        assertEquals("music", target.getString("open"))
        assertTrue(target.getBoolean("play"))
    }

    @Test fun emptyWidgetsStillDraw() {
        for (kind in HomeWidgets.providers.keys) { show(kind, 321, 130); show(kind, 321, 65) }
        assertEquals("Нет начатой аудиокниги", show("player", 321, 130).label(R.id.widget_title))
    }

    @Test fun aNewDayStartsFromZeroAndAMissedDayEndsTheStreak() {
        fill()
        val section = HomeWidgets.section(context, "goal")
        assertEquals(listOf(25, 40, 5), HomeWidgets.goal(section, at(22)).run { listOf(doneMinutes, goalMinutes, streak) })
        assertEquals(listOf(0, 40, 5), HomeWidgets.goal(section, at(23)).run { listOf(doneMinutes, goalMinutes, streak) })
        assertEquals(0, HomeWidgets.goal(section, at(24)).streak)
        section.put("activeToday", false)
        assertEquals("yesterday was not enough", 0, HomeWidgets.goal(section, at(23)).streak)
        assertEquals("5 дней подряд", show("goal", 150, 150).label(R.id.widget_label))
    }

    @Test fun upcomingDropsPastDaysAndNamesTheNearOnes() {
        fill()
        val rows = show("upcoming", 320, 190).findViewById<LinearLayout>(R.id.widget_rows)
        assertEquals(listOf("Сегодня", "Завтра", "14 янв 2027"), (0 until rows.childCount).map { rows.getChildAt(it).label(R.id.widget_label) })
        val later = show("upcoming", 320, 191, at(23)).findViewById<LinearLayout>(R.id.widget_rows)
        assertEquals("Сегодня", later.getChildAt(0).label(R.id.widget_label))
        assertEquals(2, later.childCount)
    }

    @Test fun aPressWithoutTheAppShowsThePauseAndStartsTheApp() {
        fill(playing = true)
        HomeWidgetReceiver().onReceive(context, Intent(HomeWidgets.PRESS).putExtra(HomeWidgets.COMMAND, "back"))
        assertFalse(HomeWidgets.section(context, "player").getBoolean("playing"))
        Robolectric.buildActivity(HomeWidgetActionActivity::class.java, Intent(HomeWidgets.PRESS).putExtra(HomeWidgets.COMMAND, "play")).create()
        val started = shadowOf(context).nextStartedActivity
        assertEquals(MainActivity::class.java.name, started.component!!.className)
        val target = JSONObject(started.getStringExtra(HomeWidgets.TARGET)!!)
        assertEquals("a", target.getString("id"))
        assertTrue(target.getBoolean("play"))
    }

    @Test fun oneDayAlarmOnlyWhileADatedWidgetIsPlaced() {
        val alarms = shadowOf(context.getSystemService(Context.ALARM_SERVICE) as AlarmManager)
        HomeWidgets.update(context)
        assertEquals(0, alarms.scheduledAlarms.size)
        fill()
        shadowOf(AppWidgetManager.getInstance(context)).createWidget(GoalWidget::class.java, R.layout.widget_goal)
        HomeWidgets.update(context); HomeWidgets.update(context)
        assertEquals(1, alarms.scheduledAlarms.size)
        assertEquals(listOf("goal"), HomeWidgets.placed(context))
    }

    @Test fun coversAreCroppedBetweenAPageAndASquare() {
        val file = File(context.cacheDir, "wide.png")
        file.outputStream().use { Bitmap.createBitmap(1600, 900, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it) }
        val cover = HomeWidgets.coverBitmap(context, file.path, 192, 264, 12f)!!
        assertEquals(192 to 192, cover.width to cover.height)
        file.writeText("not a picture")
        assertNull(HomeWidgets.coverBitmap(context, file.path, 192, 264, 12f))
    }
}
