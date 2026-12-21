package app.pepehub.pepehub

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import com.googlecode.tesseract.android.TessBaseAPI
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Reads the text of a screenshot on the phone with Tesseract (Russian and
 * English models shipped in assets/tessdata). Nothing leaves the device.
 */
class OcrChannel(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.pepehub/ocr")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(true)
                "recognize" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("arguments", "Expected an image path", null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        try {
                            val text = recognize(path)
                            main.post { result.success(text) }
                        } catch (e: Throwable) {
                            main.post {
                                result.error("ocr", e.message ?: "Не удалось распознать текст", null)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private companion object {
        /** tessdata_fast models shipped with this build. */
        const val MODELS = "tessdata_fast-rus-eng-1"
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    /** Copies the language models out of the APK once; Tesseract needs files. */
    private fun dataPath(): String {
        val root = File(context.filesDir, "tesseract")
        val dir = File(root, "tessdata").apply { mkdirs() }
        // Assets are compressed in the APK, so their size is unknown here: a
        // marker names the models copied; a new marker copies them again.
        val marker = File(dir, "models.version")
        val models = listOf("rus.traineddata", "eng.traineddata")
        if (marker.takeIf { it.exists() }?.readText() == MODELS &&
            models.all { File(dir, it).length() > 0 }
        ) {
            return root.absolutePath
        }
        for (name in models) {
            val target = File(dir, name)
            val partial = File(dir, "$name.part")
            context.assets.open("tessdata/$name").use { input ->
                partial.outputStream().use { input.copyTo(it) }
            }
            target.delete()
            if (!partial.renameTo(target)) throw IllegalStateException("Не удалось подготовить распознавание")
        }
        marker.writeText(MODELS)
        return root.absolutePath
    }

    private fun recognize(path: String): String {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Это не изображение")
        }
        // A long scroll capture is read in its full width; only huge images shrink.
        var sample = 1
        while (bounds.outWidth.toLong() * bounds.outHeight / (sample * sample) > 24_000_000L) sample *= 2
        var bitmap = BitmapFactory.decodeFile(
            path,
            BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            },
        ) ?: throw IllegalArgumentException("Не удалось открыть изображение")
        // Small screenshot text reads better enlarged.
        if (bitmap.width < 1000) {
            val scale = (1600f / bitmap.width).coerceAtMost(3f)
            val larger = Bitmap.createScaledBitmap(
                bitmap,
                (bitmap.width * scale).toInt(),
                (bitmap.height * scale).toInt(),
                true,
            )
            if (larger !== bitmap) bitmap.recycle()
            bitmap = larger
        }
        val tess = TessBaseAPI()
        try {
            if (!tess.init(dataPath(), "rus+eng")) {
                throw IllegalStateException("Не удалось запустить распознавание текста")
            }
            tess.setImage(bitmap)
            return tess.utF8Text ?: ""
        } finally {
            tess.recycle()
            bitmap.recycle()
        }
    }
}
