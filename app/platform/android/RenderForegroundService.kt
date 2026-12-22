package com.hdrer.hdrer_studio

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.ref.WeakReference
import java.util.WeakHashMap

/**
 * One user-initiated render at a time. Keep the existing Flutter engine alive
 * if Android recreates the Activity while the foreground service is working.
 * All calls and service lifecycle callbacks run on the Android main thread.
 */
internal object RenderBackground {
    private const val CHANNEL = "hdrer/background-processing"
    private val main = Handler(Looper.getMainLooper())
    private val configured = WeakHashMap<FlutterEngine, Boolean>()
    private var activity = WeakReference<MainActivity>(null)
    private var attachedEngine: FlutterEngine? = null
    private var retainedEngine: FlutterEngine? = null
    private var service: RenderForegroundService? = null
    private var pending: MethodChannel.Result? = null
    private var nextToken = 0L
    private var token = 0L
    private var project: File? = null
    private var interrupted: String? = null

    fun attach(host: MainActivity, engine: FlutterEngine): Boolean {
        activity = WeakReference(host)
        attachedEngine = engine
        return configured.put(engine, true) == null
    }

    fun detach(host: MainActivity, engine: FlutterEngine) {
        if (activity.get() === host && attachedEngine === engine) {
            activity.clear()
            attachedEngine = null
        }
    }

    fun currentActivity(): MainActivity = requireNotNull(activity.get()) { "HDRer Activity unavailable" }
    fun engineForActivity(): FlutterEngine? = retainedEngine
    fun retains(engine: FlutterEngine?): Boolean = engine != null && retainedEngine === engine
    fun isCurrent(id: Long): Boolean = id != 0L && token == id

    fun install(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, reply ->
            val id = call.argument<Number>("id")?.toLong() ?: 0L
            try {
                when (call.method) {
                    "start" -> start(app, engine, call.argument<String>("label") ?: "Processing", reply)
                    "project" -> {
                        check(isCurrent(id) && interrupted == null) { interrupted ?: "Render service unavailable" }
                        val dir = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                        val sandbox = File(app.applicationInfo.dataDir).canonicalPath + File.separator
                        require(dir.path.startsWith(sandbox) && File(dir, "project.txt").isFile)
                        project = dir
                        reply.success(null)
                    }
                    "update" -> {
                        if (isCurrent(id) && interrupted == null) {
                            service?.update(call.argument<String>("detail"), call.argument<Number>("progress")?.toDouble(),
                                call.argument<Boolean>("force") == true)
                        }
                        reply.success(null)
                    }
                    "finish" -> {
                        // Reply before releasing a detached engine.
                        reply.success(null)
                        if (isCurrent(id)) finish(app)
                    }
                    else -> reply.notImplemented()
                }
            } catch (e: Exception) {
                reply.error("background_processing", e.message ?: "Cannot protect render", null)
            }
        }
    }

    private fun start(app: Context, engine: FlutterEngine, label: String, reply: MethodChannel.Result) {
        if (token != 0L) {
            reply.error("background_processing", "A render is already running", null)
            return
        }
        val id = ++nextToken
        token = id
        retainedEngine = engine
        interrupted = null
        project = null
        pending = reply
        try {
            app.startForegroundService(Intent(app, RenderForegroundService::class.java)
                .putExtra("id", id).putExtra("label", label.take(80)))
        } catch (e: Exception) {
            failStart(app, id, e.message ?: "Open HDRer before starting a render")
            return
        }
        main.postDelayed({
            if (isCurrent(id) && pending != null) {
                failStart(app, id, "Android did not start the render service. Reopen HDRer and retry.")
            }
        }, 10_000)
    }

    fun started(id: Long, host: RenderForegroundService) {
        if (!isCurrent(id)) return
        service = host
        val reply = pending
        pending = null
        reply?.success(id)
        // Notification permission is optional for a foreground service. Do
        // not repeatedly prompt, and only ask while the Activity is visible.
        if (Build.VERSION.SDK_INT >= 33) {
            val visible = activity.get()
            if (visible != null && visible.hasWindowFocus() && !visible.isFinishing &&
                visible.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                val prefs = visible.getSharedPreferences("hdrer_render", Context.MODE_PRIVATE)
                if (!prefs.getBoolean("asked_notification", false)) {
                    prefs.edit().putBoolean("asked_notification", true).apply()
                    try { visible.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7143) }
                    catch (_: Exception) { /* The Activity may have just minimized. */ }
                }
            }
        }
    }

    fun failStart(context: Context, id: Long, reason: String) {
        if (!isCurrent(id)) return
        pending?.error("background_processing", reason, null)
        pending = null
        finish(context)
    }

    fun lost(context: Context, id: Long, reason: String) {
        if (!isCurrent(id) || interrupted != null) return
        if (pending != null) {
            failStart(context, id, reason)
            return
        }
        interrupted = reason
        service = null
        // Cancellation is already a cooperative native checkpoint boundary.
        // Do not delete or overwrite a finished checkpoint.
        try { project?.let { File(it, ".flutter-cancel").writeText("cancel") } } catch (_: Exception) {}
        retainedEngine?.let {
            MethodChannel(it.dartExecutor.binaryMessenger, CHANNEL)
                .invokeMethod("interrupted", mapOf("id" to id, "reason" to reason))
        }
    }

    private fun finish(context: Context) {
        token = 0L
        pending = null
        project = null
        interrupted = null
        service = null
        try { context.stopService(Intent(context, RenderForegroundService::class.java)) }
        catch (_: Exception) { /* The service may already have stopped. */ }
        val engine = retainedEngine
        retainedEngine = null
        // If the Activity was destroyed after minimizing, the render has now
        // persisted its final state. Dispose the detached engine, not the one
        // currently attached to the app.
        if (engine != null && attachedEngine !== engine) {
            main.post {
                if (attachedEngine !== engine && retainedEngine !== engine) {
                    try { engine.destroy() } catch (_: Exception) {}
                }
            }
        }
    }
}

class RenderForegroundService : Service() {
    companion object {
        private const val NOTIFICATION_CHANNEL = "hdrer_processing"
        private const val NOTIFICATION_ID = 7081
        private const val WAKE_LIMIT_MS = 6L * 60 * 60 * 1000
    }

    private var id = 0L
    private var label = "Processing"
    private var detail = "Preparing images"
    private var progress: Int? = null
    private var lastUpdate = 0L
    private var wakeLock: PowerManager.WakeLock? = null
    private var startedForeground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val incoming = intent?.getLongExtra("id", 0L) ?: 0L
        if (!RenderBackground.isCurrent(incoming)) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        id = incoming
        label = intent?.getStringExtra("label") ?: "Processing"
        detail = "Preparing images"
        progress = null
        try {
            val manager = requireNotNull(getSystemService(NotificationManager::class.java))
            manager.createNotificationChannel(NotificationChannel(NOTIFICATION_CHANNEL,
                "HDRer processing", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Progress of user-started HDR rendering"
            })
            val notification = notification()
            // Media processing is the appropriate Android 15+ service type.
            // Earlier releases classify local file processing as data sync.
            if (Build.VERSION.SDK_INT >= 35) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING)
            } else if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            startedForeground = true
            if (wakeLock?.isHeld != true) {
                wakeLock = requireNotNull(getSystemService(PowerManager::class.java))
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "HDRer:render").apply {
                        setReferenceCounted(false)
                        acquire(WAKE_LIMIT_MS)
                    }
            }
            RenderBackground.started(id, this)
        } catch (e: Exception) {
            RenderBackground.failStart(this, id, e.message ?: "Cannot start background processing")
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun notification(): Notification {
        val open = (packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)).apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val pendingOpen = PendingIntent.getActivity(this, 7081, open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, NOTIFICATION_CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_gallery)
            .setContentTitle("HDRer · $label")
            .setContentText(detail.take(150))
            .setStyle(Notification.BigTextStyle().bigText(detail.take(300)))
            .setContentIntent(pendingOpen)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setProgress(100, progress ?: 0, progress == null)
            .build()
    }

    fun update(message: String?, fraction: Double?, force: Boolean) {
        if (!startedForeground) return
        if (!message.isNullOrBlank()) detail = message
        if (fraction != null && fraction.isFinite()) progress = (fraction.coerceIn(0.0, 1.0) * 100).toInt()
        val now = SystemClock.elapsedRealtime()
        if (!force && now - lastUpdate < 1000L) return
        lastUpdate = now
        try { getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification()) }
        catch (_: Exception) { /* Notification denial does not stop the render. */ }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        RenderBackground.lost(this, id, "Android's background processing time limit was reached. Resume from the last checkpoint.")
        stopSelf()
    }

    override fun onDestroy() {
        try { if (wakeLock?.isHeld == true) wakeLock?.release() } catch (_: Exception) {}
        wakeLock = null
        if (startedForeground) stopForeground(STOP_FOREGROUND_REMOVE)
        startedForeground = false
        RenderBackground.lost(this, id, "Android stopped background protection. Resume from the last checkpoint.")
        super.onDestroy()
    }
}
