package app.pepehub.pepehub

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView

/** Settings of one placed widget: what «Продолжить» shows, and the colours. */
class HomeWidgetConfigActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        if (id == AppWidgetManager.INVALID_APPWIDGET_ID) { finish(); return }
        // Leaving with «Назад» keeps the widget with its current settings.
        setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id))
        title = "Настройки виджета"
        val pad = (20 * resources.displayMetrics.density).toInt()
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(pad, pad / 2, pad, pad) }
        val settings = HomeWidgets.settings(this)

        fun choice(label: String, key: String, fallback: String, options: List<Pair<String, String>>): () -> String {
            box.addView(TextView(this).apply { text = label; textSize = 16f; setPadding(0, pad / 2, 0, pad / 4) })
            val group = RadioGroup(this)
            val saved = settings.getString(key, fallback)
            options.forEachIndexed { index, (value, name) ->
                group.addView(RadioButton(this).apply {
                    this.id = index + 1; text = name; textSize = 16f; minHeight = pad * 2; isChecked = value == saved
                })
            }
            box.addView(group)
            return { options.getOrNull(group.checkedRadioButtonId - 1)?.first ?: fallback }
        }
        val provider = AppWidgetManager.getInstance(this).getAppWidgetInfo(id)?.provider?.className
        val source = if (provider != ContinueWidget::class.java.name) null
            else choice("Что показывать", "source:$id", "all", listOf("all" to "Последнее из всего",
                "book" to "Только книги", "audio" to "Только аудиокниги", "video" to "Только видео"))
        val theme = choice("Цвета", "theme:$id", "app", listOf("app" to "Как в PepeHub", "system" to "Как в системе"))
        box.addView(Button(this).apply {
            text = "Готово"
            setOnClickListener {
                val edit = settings.edit().putString("theme:$id", theme())
                if (source != null) edit.putString("source:$id", source())
                edit.apply()
                HomeWidgets.update(applicationContext)
                finish()
            }
        })
        setContentView(ScrollView(this).apply { addView(box) })
    }
}
