package com.spyou.watch_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.MethodChannel

/**
 * Mihon-style "Bibliothek wird aktualisiert" foreground service.
 *
 * The library update itself runs in Dart (UnreadCounts.updateNow) on the
 * cached FlutterEngine, which outlives MainActivity. Without a foreground
 * service Android freezes / kills the process as soon as the app is left, so
 * the update stopped. This service only keeps the process awake while an
 * update runs and shows its progress; a "Abbrechen" action stops it.
 *
 * Driven from Dart via the "zangetsu/library_update" channel:
 *   start(total)                -> foreground notification
 *   progress(done,total,title)  -> updates the progress bar
 *   finish(titles,newItems,failed) -> stops, posts a result notification
 */
class LibraryUpdateService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
        wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "zangetsu:library_update")
            .apply {
                setReferenceCounted(false)
                // Safety net: never hold the CPU longer than an hour.
                acquire(60 * 60 * 1000L)
            }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_CANCEL) {
            channel?.invokeMethod("cancel", null)
            update(this, lastDone, lastTotal, "Wird abgebrochen…")
            return START_NOT_STICKY
        }
        val n = buildProgress(this, lastDone, lastTotal, null)
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTI_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTI_ID, n)
        }
        // The update lives in Dart memory: if the process dies there is nothing
        // to resume, so don't let the system restart an empty service.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        try { wakeLock?.release() } catch (_: Exception) {}
        wakeLock = null
        val tasks = whenIdle.toList()
        whenIdle.clear()
        tasks.forEach { runCatching { it() } }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "library_update"
        private const val CHANNEL_DONE = "library_update_done"
        private const val NOTI_ID = 4301
        private const val NOTI_DONE_ID = 4302
        private const val ACTION_CANCEL = "com.spyou.watch_app.LIBRARY_UPDATE_CANCEL"

        @Volatile
        var running = false
            private set

        /** Dart side of "zangetsu/library_update", for the cancel action. */
        @Volatile
        var channel: MethodChannel? = null

        private var lastDone = 0
        private var lastTotal = 0
        private val whenIdle = mutableListOf<() -> Unit>()
        private val main = Handler(Looper.getMainLooper())

        /** Runs [task] once no update is running (now, if none is). */
        fun runWhenIdle(task: () -> Unit) {
            if (running) whenIdle.add(task) else task()
        }

        fun handle(ctx: Context, method: String, args: Map<*, *>?): Boolean {
            val app = ctx.applicationContext
            when (method) {
                "start" -> {
                    lastDone = 0
                    lastTotal = (args?.get("total") as? Number)?.toInt() ?: 0
                    NotificationManagerCompat.from(app).cancel(NOTI_DONE_ID)
                    val i = Intent(app, LibraryUpdateService::class.java)
                    return try {
                        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(i)
                        else app.startService(i)
                        true
                    } catch (_: Exception) {
                        // E.g. started while already in the background: the
                        // update still runs, just not protected.
                        false
                    }
                }
                "progress" -> {
                    lastDone = (args?.get("done") as? Number)?.toInt() ?: lastDone
                    lastTotal = (args?.get("total") as? Number)?.toInt() ?: lastTotal
                    if (running) update(app, lastDone, lastTotal, args?.get("title") as? String)
                }
                "finish" -> {
                    app.stopService(Intent(app, LibraryUpdateService::class.java))
                    // stopService drops the foreground notification; make sure.
                    main.postDelayed({ NotificationManagerCompat.from(app).cancel(NOTI_ID) }, 300)
                    val newItems = (args?.get("newItems") as? Number)?.toInt() ?: 0
                    val failed = (args?.get("failed") as? Number)?.toInt() ?: 0
                    val canceled = args?.get("canceled") == true
                    val appVisible = MainActivity.current?.get() != null
                    // Only tell about the result when the app isn't open (the
                    // app shows its own snackbar then).
                    if (!appVisible && (newItems > 0 || failed > 0 || canceled)) {
                        postDone(app, newItems, failed, canceled)
                    }
                }
                else -> return false
            }
            return true
        }

        private fun ensureChannels(ctx: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = ctx.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL, "Bibliothek-Update", NotificationManager.IMPORTANCE_LOW)
                        .apply { setShowBadge(false) },
                )
            }
            if (nm.getNotificationChannel(CHANNEL_DONE) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL_DONE, "Neue Kapitel", NotificationManager.IMPORTANCE_DEFAULT),
                )
            }
        }

        private fun openApp(ctx: Context): PendingIntent? {
            val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
                ?.apply { flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP }
                ?: return null
            return PendingIntent.getActivity(
                ctx, NOTI_ID, launch,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        private fun buildProgress(ctx: Context, done: Int, total: Int, title: String?): Notification {
            ensureChannels(ctx)
            val cancel = PendingIntent.getService(
                ctx, 1,
                Intent(ctx, LibraryUpdateService::class.java).setAction(ACTION_CANCEL),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val heading = if (total > 0) "Bibliothek wird aktualisiert ($done/$total)"
            else "Bibliothek wird aktualisiert…"
            return NotificationCompat.Builder(ctx, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle(heading)
                .setContentText(title ?: "")
                .setProgress(total.coerceAtLeast(0), done.coerceAtMost(total.coerceAtLeast(0)), total <= 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setContentIntent(openApp(ctx))
                .addAction(0, "Abbrechen", cancel)
                .build()
        }

        private fun update(ctx: Context, done: Int, total: Int, title: String?) {
            runCatching {
                NotificationManagerCompat.from(ctx).notify(NOTI_ID, buildProgress(ctx, done, total, title))
            }
        }

        private fun postDone(ctx: Context, newItems: Int, failed: Int, canceled: Boolean) {
            ensureChannels(ctx)
            val title = when {
                canceled -> "Bibliothek-Update abgebrochen"
                newItems == 1 -> "1 neues Kapitel"
                newItems > 1 -> "$newItems neue Kapitel"
                else -> "Bibliothek aktualisiert"
            }
            val text = if (failed > 0) "$failed Titel fehlgeschlagen" else null
            val n = NotificationCompat.Builder(ctx, CHANNEL_DONE)
                .setSmallIcon(ctx.applicationInfo.icon)
                .setContentTitle(title)
                .apply { if (text != null) setContentText(text) }
                .setAutoCancel(true)
                .setContentIntent(openApp(ctx))
                .build()
            runCatching { NotificationManagerCompat.from(ctx).notify(NOTI_DONE_ID, n) }
        }
    }
}
