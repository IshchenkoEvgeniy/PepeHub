package app.pepehub.pepehub

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Data for the home screen widgets from Dart, and their taps back to it. */
class HomeWidgetChannel(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.pepehub/home_widgets")
    private var ready = false

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "ready" -> { ready = true; current = this; result.success(null) }
                    "next" -> result.success(targets.pollFirst())
                    "update" -> {
                        val sections = (call.arguments as? Map<*, *>).orEmpty()
                        HomeWidgets.save(context, sections.entries.associate { "${it.key}" to "${it.value}" })
                        HomeWidgets.update(context)
                        result.success(HomeWidgets.placed(context))
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("home_widgets", e.message, null)
            }
        }
    }

    /** A tap that opens the app: kept until Dart asks for it. */
    fun receive(intent: Intent?) {
        if (intent?.action != HomeWidgets.OPEN) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val target = intent.getStringExtra(HomeWidgets.TARGET) ?: return
        if (targets.size >= 4) targets.pollFirst()
        targets.addLast(target)
        channel.invokeMethod("open", null)
    }

    fun restarted() { ready = false; if (current === this) current = null }
    fun dispose() { restarted(); channel.setMethodCallHandler(null) }

    companion object {
        private val targets = java.util.ArrayDeque<String>()
        private var current: HomeWidgetChannel? = null

        /** False when the app is not running: nobody can carry the command out. */
        fun command(name: String): Boolean {
            val live = current?.takeIf { it.ready } ?: return false
            live.channel.invokeMethod("command", name)
            return true
        }

        fun placed() { current?.takeIf { it.ready }?.channel?.invokeMethod("placed", null) }
    }
}

/** Player buttons while a book plays, and the change of the day. */
class HomeWidgetReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val command = intent.getStringExtra(HomeWidgets.COMMAND)
        if (intent.action == HomeWidgets.PRESS && command != null) {
            if (HomeWidgetChannel.command(command)) return
            // The app was stopped while playing: show that, the next tap starts it.
            HomeWidgets.stopped(context)
        }
        HomeWidgets.update(context)
    }
}

/**
 * Player buttons while nothing plays. An invisible activity, because Android
 * lets only an activity start the app when it is not running.
 */
class HomeWidgetActionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val command = intent.getStringExtra(HomeWidgets.COMMAND)
        if (command != null && !HomeWidgetChannel.command(command)) {
            val music = command.startsWith("music-")
            val target = HomeWidgets.section(this, if (music) "music" else "player").optJSONObject("target")
            if (target != null && (music || command == "play")) target.put("play", true)
            startActivity(HomeWidgets.openIntent(this, target))
        }
        finish()
    }
}
