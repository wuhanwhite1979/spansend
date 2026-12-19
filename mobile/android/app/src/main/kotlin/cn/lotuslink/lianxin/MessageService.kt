@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

// A normal app launch shares the Activity's existing Flutter engine. If
// Android restarts this foreground service after reclaiming our process, it
// also needs the account, signalling connection, data channels and alerts.
class MessageService : Service() {
    companion object {
        const val CHANNEL = "lx_background"
        private const val PREFS = "lotus_service"
        fun remember(app: Context, enabled: Boolean) {
            val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (prefs.getBoolean("receive", false) != enabled)
                prefs.edit().putBoolean("receive", enabled).apply()
        }
        var changed: ((String) -> Unit)? = null
        var restored: (() -> Unit)? = null
        var running = false
            private set
    }
    private val main = Handler(Looper.getMainLooper())
    private val maintain = object:Runnable {
        override fun run() {
            if(!running)return
            changed?.invoke("maintain")
            main.postDelayed(this,10000)
        }
    }
    // All engine handovers run on Android's main thread. A later tap on a
    // notification attaches MainActivity to this session, never a second one.
    private val startupTimeout = Runnable {
        if (BackgroundSession.held != null) stopSelf()
    }
    private fun restoreInbox() {
        check(BackgroundSession.held == null && changed == null)
        val app = applicationContext
        val engine = FlutterEngine(app)
        val bus = engine.dartExecutor.binaryMessenger
        try {
            val rtc = LotusRtc(app, bus, engine.renderer)
            val alerts = LotusAlerts(app, bus)
            BackgroundSession.held = BackgroundSession(engine, alerts, rtc)
            MethodChannel(bus, "lotus/native").setMethodCallHandler { call, result ->
                when (call.method) {
                    "folder" -> if (Membership.ready) result.success(app.filesDir.absolutePath)
                                else result.error("MEMBER","Session unavailable",null)
                    else -> result.notImplemented()
                }
            }
            restored = {
                main.removeCallbacks(startupTimeout)
                restored = null
            }
            main.postDelayed(startupTimeout, 60000)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(), listOf("restore-inbox")
            )
        } catch (e: Exception) {
            if (BackgroundSession.held == null) engine.destroy()
            throw e
        }
    }
    override fun onBind(intent: Intent?) = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (running) return START_STICKY
        val needsEngine = changed == null
        if (needsEngine && (!getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getBoolean("receive", false) || !java.io.File(filesDir, "social2.json").isFile)) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            val manager = getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, "Background Sync",
                    NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                    setSound(null, null)
                })
            }
            val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
                          else Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
            val open = PendingIntent.getActivity(this, 10, Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val notice = builder.setContentTitle("SpanSend background sync active")
                .setContentText("Tap to open SpanSend · Disable in Me → Settings")
                .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
                .setSmallIcon(R.drawable.ic_reminder).setShowWhen(false)
                .setVisibility(Notification.VISIBILITY_SECRET).build()
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(801, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING)
            } else startForeground(801, notice)
            running = true
            if (needsEngine) restoreInbox()
            main.postDelayed(maintain,10000)
            changed?.invoke("started")
        } catch (_: Exception) {
            stopSelf()
            changed?.invoke("failed")
            return START_NOT_STICKY
        }
        return START_STICKY
    }
    override fun onDestroy() {
        running = false
        main.removeCallbacks(maintain)
        main.removeCallbacks(startupTimeout)
        restored = null

        stopForeground(STOP_FOREGROUND_REMOVE)
        changed?.invoke("stopped")
        BackgroundSession.releaseIfIdle()
        super.onDestroy()
    }
}
