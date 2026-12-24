package app.pepehub.pepehub

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : AudioServiceActivity() {
    companion object {
        private val channels = java.util.WeakHashMap<FlutterEngine, AudioFolderChannel>()
        private val bookChannels = java.util.WeakHashMap<FlutterEngine, BookFileChannel>()
        private val videoChannels = java.util.WeakHashMap<FlutterEngine, VideoFilesChannel>()
        private val videoWindowChannels = java.util.WeakHashMap<FlutterEngine, VideoWindowChannel>()
        private val folderChannels = java.util.WeakHashMap<FlutterEngine, FolderFilesChannel>()
        private val updateChannels = java.util.WeakHashMap<FlutterEngine, UpdateChannel>()
        private val reminderChannels = java.util.WeakHashMap<FlutterEngine, ReminderChannel>()
        private val readerWindowChannels = java.util.WeakHashMap<FlutterEngine, ReaderWindowChannel>()
        private val driveChannels = java.util.WeakHashMap<FlutterEngine, GoogleDriveChannel>()
        private val ocrChannels = java.util.WeakHashMap<FlutterEngine, OcrChannel>()
        private val widgetChannels = java.util.WeakHashMap<FlutterEngine, HomeWidgetChannel>()
        private const val LEGACY_SYNC_JOB_ID = 42591
    }
    private var folders: AudioFolderChannel? = null
    private var books: BookFileChannel? = null
    private var videos: VideoFilesChannel? = null
    private var videoWindow: VideoWindowChannel? = null
    private var folderFiles: FolderFilesChannel? = null
    private var updates: UpdateChannel? = null
    private var reminders: ReminderChannel? = null
    private var readerWindow: ReaderWindowChannel? = null
    private var drive: GoogleDriveChannel? = null
    private var widgets: HomeWidgetChannel? = null
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState?.getBoolean("bookIntentConsumed") != true) { books?.receive(intent); widgets?.receive(intent) }
        // Background device synchronization was removed; drop its scheduled job.
        getSystemService(android.app.job.JobScheduler::class.java)?.cancel(LEGACY_SYNC_JOB_ID)
    }
    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        books?.receive(intent)
        widgets?.receive(intent)
    }
    override fun onSaveInstanceState(outState: android.os.Bundle) {
        outState.putBoolean("bookIntentConsumed", true)
        super.onSaveInstanceState(outState)
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        reminders = reminderChannels[flutterEngine] ?: ReminderChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            reminderChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); reminderChannels.remove(flutterEngine) }
            })
        }
        reminders?.attach(this)
        updates = updateChannels[flutterEngine] ?: UpdateChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            updateChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); updateChannels.remove(flutterEngine) }
            })
        }
        updates?.attach(this)
        folders = channels[flutterEngine] ?: AudioFolderChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            channels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); channels.remove(flutterEngine) }
            })
        }
        folders?.attach(this)
        books = bookChannels[flutterEngine] ?: BookFileChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            bookChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); bookChannels.remove(flutterEngine) }
            })
        }
        books?.attach(this)
        videos = videoChannels[flutterEngine] ?: VideoFilesChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            videoChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); videoChannels.remove(flutterEngine) }
            })
        }
        videos?.attach(this)
        videoWindow = videoWindowChannels[flutterEngine] ?: VideoWindowChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            videoWindowChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() { channel.reset() }
                override fun onEngineWillDestroy() { channel.dispose(); videoWindowChannels.remove(flutterEngine) }
            })
        }
        videoWindow?.attach(this)
        folderFiles = folderChannels[flutterEngine] ?: FolderFilesChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            folderChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); folderChannels.remove(flutterEngine) }
            })
        }
        folderFiles?.attach(this)
        readerWindow = readerWindowChannels[flutterEngine] ?: ReaderWindowChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            readerWindowChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); readerWindowChannels.remove(flutterEngine) }
            })
        }
        readerWindow?.attach(this)
        drive = driveChannels[flutterEngine] ?: GoogleDriveChannel(flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            driveChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); driveChannels.remove(flutterEngine) }
            })
        }
        drive?.attach(this)
        widgets = widgetChannels[flutterEngine] ?: HomeWidgetChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            widgetChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() { channel.restarted() }
                override fun onEngineWillDestroy() { channel.dispose(); widgetChannels.remove(flutterEngine) }
            })
        }
        ocrChannels[flutterEngine] ?: OcrChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger).also { channel ->
            ocrChannels[flutterEngine] = channel
            flutterEngine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() { channel.dispose(); ocrChannels.remove(flutterEngine) }
            })
        }
    }
    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (readerWindow?.handleKey(event) == true) return true
        return super.dispatchKeyEvent(event)
    }
    override fun onPostResume() {
        super.onPostResume()
        readerWindow?.reapply()
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            videoWindow?.reapply()
            readerWindow?.reapply()
        }
    }
    override fun onResume() {
        super.onResume()
        updates?.onResume()
    }
    override fun onPause() {
        updates?.onPause()
        super.onPause()
    }
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (drive?.onActivityResult(requestCode, resultCode, data) != true &&
            updates?.onActivityResult(requestCode) != true &&
            folderFiles?.onActivityResult(requestCode, resultCode, data) != true &&
            books?.onActivityResult(requestCode, resultCode, data) != true &&
            videos?.onActivityResult(requestCode, resultCode, data) != true &&
            folders?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }
    override fun onUserLeaveHint() {
        videoWindow?.onUserLeaveHint()
        super.onUserLeaveHint()
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (reminders?.onPermissions(requestCode, grantResults) != true &&
            videos?.onPermissions(requestCode, grantResults) != true) super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
    override fun onPictureInPictureModeChanged(inPictureInPicture: Boolean, configuration: android.content.res.Configuration) {
        super.onPictureInPictureModeChanged(inPictureInPicture, configuration)
        videoWindow?.onPipChanged(inPictureInPicture)
    }
    override fun onPictureInPictureUiStateChanged(state: android.app.PictureInPictureUiState) {
        super.onPictureInPictureUiStateChanged(state)
        if (android.os.Build.VERSION.SDK_INT >= 35 && state.isTransitioningToPip) videoWindow?.onPipChanged(true)
    }
    override fun onDestroy() {
        folders?.detach(this)
        books?.detach(this)
        videos?.detach(this)
        videoWindow?.detach(this)
        folderFiles?.detach(this)
        updates?.detach(this)
        reminders?.detach(this)
        readerWindow?.detach(this)
        super.onDestroy()
    }
}
