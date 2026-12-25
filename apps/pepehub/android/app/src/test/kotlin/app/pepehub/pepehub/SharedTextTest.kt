package app.pepehub.pepehub

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMethodCodec
import io.flutter.plugin.common.MethodCall
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Text shared to PepeHub, requests handed to an assistant and copied pictures. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26, 35])
class SharedTextTest {
    private lateinit var activity: Activity
    private lateinit var channel: BookFileChannel
    private var handler: BinaryMessenger.BinaryMessageHandler? = null

    @Before fun setup() {
        activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.application).checkActivities(true)
        val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader,
            arrayOf(BinaryMessenger::class.java)) { _, method, args ->
            if (method.name == "setMessageHandler") handler = args[1] as BinaryMessenger.BinaryMessageHandler?
            null
        } as BinaryMessenger
        channel = BookFileChannel(activity, messenger)
    }
    @After fun close() { channel.dispose() }

    private fun call(method: String, args: Any? = null): Any? {
        val message = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall(method, args))
        message.flip()
        var reply: ByteBuffer? = null
        handler!!.onMessage(message) { reply = it }
        val deadline = System.nanoTime() + 5_000_000_000L
        while (reply == null && System.nanoTime() < deadline) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        return StandardMethodCodec.INSTANCE.decodeEnvelope(reply!!.apply { flip() })
    }
    private fun share(text: String?, subject: String? = null) = Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(Intent.EXTRA_TEXT, text)
        putExtra(Intent.EXTRA_SUBJECT, subject)
    }

    @Test fun sharedTextWaitsInTheQueueWithItsTitle() {
        channel.receive(share("https://example.com/1", "Гиперион"))
        channel.receive(share("  "))
        channel.receive(share("Дюна"))
        assertEquals(mapOf("text" to "Гиперион\nhttps://example.com/1"), call("next"))
        assertEquals(mapOf("text" to "Дюна"), call("next"))
        assertNull(call("next"))
    }

    @Test fun aRequestGoesOnlyToTheChosenAssistant() {
        val target = "com.google.android.apps.bard"
        assertNull(call("ask", mapOf("text" to "Запрос", "package" to target)))
        val component = ComponentName(target, "$target.Share")
        shadowOf(activity.packageManager).addActivityIfNotPresent(component)
        shadowOf(activity.packageManager).addIntentFilterForActivity(component,
            IntentFilter(Intent.ACTION_SEND).apply { addCategory(Intent.CATEGORY_DEFAULT); addDataType("text/plain") })
        assertEquals("shared", call("ask", mapOf("text" to "Запрос", "package" to target)))
        val sent = shadowOf(activity).nextStartedActivity
        assertEquals(target, sent.`package`)
        assertEquals("Запрос", sent.getStringExtra(Intent.EXTRA_TEXT))
    }

    @Test fun onlyAPictureIsTakenFromTheClipboard() {
        val clipboard = activity.getSystemService(ClipboardManager::class.java)
        clipboard.setPrimaryClip(ClipData.newPlainText("", "текст"))
        assertNull(call("clipboardImage"))
        val own = Uri.parse("content://${activity.packageName}.bookfiles/a.png")
        clipboard.setPrimaryClip(ClipData.newRawUri("", own))
        assertNull(call("clipboardImage"))
    }
}
