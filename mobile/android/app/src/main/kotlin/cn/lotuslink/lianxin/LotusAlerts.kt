@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.Manifest
import android.app.*
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class LotusAlerts(initial: android.content.Context, messenger: BinaryMessenger) {
    private val host = initial.applicationContext
    private var attached: Activity? = initial as? Activity
    fun attach(next: Activity) {
        attached=next
        newIntent(next.intent)
    }
    fun detach() {
        resume(false)
        permission?.success(false)
        permission=null
        attached=null
    }
    companion object {
        const val PERMISSION = 831
        private const val TARGET = "app.spansend.bridge.ALERT."
        private const val MARKER = "lotus.notification.key"
        private fun marker(app: android.content.Context): String {
            val prefs = app.getSharedPreferences("lotus_service", android.content.Context.MODE_PRIVATE)
            return prefs.getString(MARKER, null) ?: java.util.UUID.randomUUID().toString().also {
                prefs.edit().putString(MARKER, it).apply()
            }
        }

        // Preserve only an internal PendingIntent destination. Never forward
        // exported launcher extras, deep links or arbitrary Flutter arguments.
        fun launcher(app: android.content.Context, input: Intent?): Intent {
            val clean = Intent(app, MainActivity::class.java).setAction(Intent.ACTION_MAIN)
            val action = input?.action ?: return clean
            if (action.startsWith(TARGET) && action.length <= TARGET.length + 80 &&
                runCatching { input.getStringExtra(MARKER) == marker(app) }.getOrDefault(false)) {
                clean.action = action
            }
            return clean
        }

        fun destination(app: android.content.Context, target: String) =
            Intent(app, MainActivity::class.java).setAction(TARGET + target)
                .putExtra(MARKER, marker(app))
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)

        private const val ITEM = 802
        private const val RING = "incoming"
        private val tones = arrayOf("Spring", "Bamboo", "Chime", "Starlight", "Tap", "Dew")
        private val rings = arrayOf("Morning Dew", "Clear Echo", "Night Breeze")
    }
    private val bridge = MethodChannel(messenger, "lotus/alerts")
    private val main = Handler(Looper.getMainLooper())
    private val manager = host.getSystemService(NotificationManager::class.java)
    private val audio = host.getSystemService(AudioManager::class.java)
    private val service = Intent(host, MessageService::class.java)
    private var permission: MethodChannel.Result? = null
    private var player: MediaPlayer? = null
    private var resumed = false
    private var enabled = false
    private var target: String? = readTarget(attached?.intent)
    private var incoming: MethodCall? = null
    private var inAppRing: Boolean? = null
    private var lastMessage = -1000L
    private var speechUntil = 0L
    private val limitRing = Runnable { stopRing() }

    private fun readTarget(intent: Intent?): String? {
        val action = intent?.action ?: return null
        if (!action.startsWith(TARGET)) return null
        intent.action = Intent.ACTION_MAIN
        return action.substring(TARGET.length).takeIf { it.length in 1..80 }
    }

    fun newIntent(intent: Intent) {
        target = readTarget(intent) ?: return
        bridge.invokeMethod("tap", null)
    }
    fun resume(on: Boolean) {
        resumed = on
        if (!Membership.ready) return
        if (on && enabled && !MessageService.running) runCatching { sync(true) }
        if (!on && enabled && MessageService.running) bridge.invokeMethod("maintain", null)
        refreshRing()
    }
    private fun visible() = resumed &&
        host.getSystemService(PowerManager::class.java).isInteractive &&
        !host.getSystemService(KeyguardManager::class.java).isKeyguardLocked

    private fun allowed() = manager.areNotificationsEnabled() &&
        (Build.VERSION.SDK_INT < 33 || host.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED)

    fun permissionResult() {
        permission?.success(allowed())
        permission = null
    }
    // The system, not the app, decides. Do not persist a successful launch
    // as a grant. Some ROMs also apply their own background restrictions.
    private fun powerAllowed(): Boolean? = runCatching {
        host.getSystemService(PowerManager::class.java)
            .isIgnoringBatteryOptimizations(host.packageName)
    }.getOrNull()

    private fun restricted() = Build.VERSION.SDK_INT >= 28 && runCatching {
        host.getSystemService(ActivityManager::class.java).isBackgroundRestricted
    }.getOrDefault(false)

    private fun openPower(automatic: Boolean): Boolean {
        val activity = attached ?: return false
        if (!resumed || activity.isFinishing || activity.isDestroyed) return false
        val uri = Uri.fromParts("package", host.packageName, null)
        fun launch(intent: Intent) = runCatching { activity.startActivity(intent) }.isSuccess
        // This messenger depends on a live peer connection, not an FCM server.
        if (powerAllowed() == false && !restricted() &&
            launch(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, uri))) {
            return true
        }
        if (automatic) return false
        return launch(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, uri)) ||
            launch(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
    }

    private fun sync(wanted: Boolean): Map<String,Boolean?> {
        // Persist just the service preference, never identity, names or messages.
        MessageService.remember(host, wanted)
        enabled = wanted
        MessageService.restored?.invoke()
        if (!enabled) {
            host.stopService(service)
            manager.activeNotifications.filter { it.id == ITEM }.forEach { manager.cancel(it.tag, ITEM) }
        } else if (!MessageService.running && resumed) {
            try {
                if (Build.VERSION.SDK_INT >= 26) host.startForegroundService(service)
                else host.startService(service)
            } catch (_: Exception) {
                enabled = false
            }
        }
        return mapOf("permission" to allowed(), "running" to (enabled && MessageService.running),
            "powerAllowed" to powerAllowed(), "restricted" to restricted())
    }

    private fun lockMember() {
        enabled=false
        target=null
        runCatching { stopRing() }
        runCatching { stopPlayer() }
        runCatching { manager.activeNotifications.filter { it.id == ITEM }.forEach { manager.cancel(it.tag, ITEM) } }
        host.stopService(service)
    }

    init {
        Membership.watch(this, ::lockMember)
        Membership.attach(host, messenger)
        AccountVault.attach(host, messenger)
        MessageService.changed = { bridge.invokeMethod(it, null) }
        bridge.setMethodCallHandler { c, r ->
            try {
                if (c.method == "memberLock") {
                    lockMember()
                    r.success(null)
                    return@setMethodCallHandler
                }
                if (!Membership.ready && c.method != "restoreFailed") {
                    r.error("MEMBER", "Session unavailable", null)
                    return@setMethodCallHandler
                }
                when (c.method) {
                    "request" -> {
                        if (Build.VERSION.SDK_INT >= 33 && !allowed() && permission == null) {
                            permission = r
                            checkNotNull(attached).requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION)
                        } else r.success(allowed())
                    }
                    "sync" -> r.success(sync(c.argument<Boolean>("enabled") == true))
                    "restoreFailed" -> {
                        r.success(null)
                        if (attached == null) host.stopService(service)
                    }
                    "power" -> r.success(openPower(c.argument<Boolean>("automatic") == true))
                    "settings" -> {
                        val intent = if (Build.VERSION.SDK_INT >= 26)
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE,host.packageName)
                        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + host.packageName))
                        checkNotNull(attached).startActivity(intent)
                        r.success(null)
                    }
                    "consume" -> { val value = target; target = null; r.success(value) }
                    "background" -> {
                        val moved = attached?.moveTaskToBack(true) == true
                        if (moved) ExitSummary.notedBack(host)
                        r.success(moved)
                    }
                    "diagnosis" -> Thread {
                        val text = runCatching { ExitSummary.read(host) }.getOrDefault("Failed to read exit logs")
                        main.post { r.success(text) }
                    }.start()
                    "clear" -> {
                        val key = c.argument<String>("target")
                        if (key == "*") manager.activeNotifications.filter {
                            it.id == ITEM && it.tag?.startsWith("chat:") == true
                        }.forEach { manager.cancel(it.tag, ITEM) }
                        else manager.cancel(key, ITEM)
                        r.success(null)
                    }
                    "preview" -> r.success(incoming == null && play(c, false))
                    "stopPreview" -> { if (incoming == null) stopPlayer(); r.success(null) }
                    "notify" -> { alert(c); r.success(null) }
                    "test" -> r.success(enabled && allowed() && post(c))
                    "ring" -> {
                        stopRing()
                        incoming = c
                        refreshRing()
                        main.postDelayed(limitRing, 38500)
                        r.success(null)
                    }
                    "stopRing" -> { stopRing(); r.success(null) }
                    else -> r.notImplemented()
                }
            } catch (_: Exception) {
                if (c.method == "request") permission = null
                r.error("ALERT", "Failed to update alert settings", null)
            }
        }
    }

    private fun alert(c: MethodCall) {
        val now = SystemClock.elapsedRealtime()
        val chat = c.argument<String>("kind") == "chat"
        val quiet = c.argument<Boolean>("quiet") == true || incoming != null ||
            (chat && (now < speechUntil || now - lastMessage < 850))
        if (visible()) {
            if (quiet || c.argument<Boolean>("front") == false) return
            if (!play(c, false)) return
        } else {
            if (!enabled || !allowed() || !post(c, quiet)) return
        }
        if (chat && !quiet) lastMessage = now
        if (!quiet && c.argument<Boolean>("say") == true) speechUntil = now + 3200
    }

    private fun stopRing() {
        main.removeCallbacks(limitRing)
        if (incoming != null) {
            stopPlayer()
            manager.cancel(RING, ITEM)
        }
        incoming = null
        inAppRing = null
    }
    // Only one sound source at a time: the in-app player OR the system channel.
    private fun refreshRing() {
        val c = incoming ?: return
        val front = visible()
        if (front == inAppRing) return
        inAppRing = front
        stopPlayer()
        manager.cancel(RING, ITEM)
        runCatching {
            if (front) play(c, true) else if (enabled && allowed()) post(c)
        }
    }

    private fun asset(c: MethodCall): String? {
        val tone = c.argument<Int>("tone") ?: -1
        return when {
            c.argument<String>("kind") == "call" -> if (tone in rings.indices) "lx_ring_$tone" else null
            c.argument<Boolean>("say") == true -> if (tone in tones.indices) "lx_say_$tone" else "lx_voice"
            tone in tones.indices -> "lx_tone_$tone"
            else -> null
        }
    }

    private fun soundUri(name: String) = Uri.parse("android.resource://${host.packageName}/raw/$name")
    private fun attrs(call: Boolean) = AudioAttributes.Builder()
        .setUsage(if (call) AudioAttributes.USAGE_NOTIFICATION_RINGTONE else AudioAttributes.USAGE_NOTIFICATION)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()

    private fun stopPlayer() {
        player?.release()
        player = null
    }
    private fun play(c: MethodCall, repeat: Boolean): Boolean {
        stopPlayer()
        val name = asset(c) ?: return false
        if (audio.ringerMode != AudioManager.RINGER_MODE_NORMAL ||
            manager.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL) return false
        val call = c.argument<String>("kind") == "call"
        if (audio.getStreamVolume(if (call) AudioManager.STREAM_RING else AudioManager.STREAM_NOTIFICATION) == 0) return false
        val p = MediaPlayer()
        player = p
        try {
            p.setAudioAttributes(attrs(call))
            p.setDataSource(host, soundUri(name))
            p.isLooping = repeat
            p.setOnPreparedListener { if (player === it) it.start() }
            p.setOnCompletionListener { if (player === it) stopPlayer() }
            p.setOnErrorListener { mp, _, _ -> if (mp === player) stopPlayer(); true }
            p.prepareAsync()
            return true
        } catch (_: Exception) {
            stopPlayer()
            return false
        }
    }

    private fun post(c: MethodCall, quiet: Boolean = false): Boolean {
        val kind = c.argument<String>("kind") ?: return false
        val key = c.argument<String>("target") ?: return false
        val call = kind == "call"
        val (title, body) = when {
            c.method == "test" -> "SpanSend · Test Alert" to "Test notification received"
            call -> (if (c.argument<Boolean>("video") == true) "SpanSend · Incoming Video Call"
                    else "SpanSend · Incoming Voice Call") to "Tap to answer or decline"
            kind == "friend" -> "SpanSend · Pairing Request" to "Someone wants to pair with you"
            kind == "approved" -> "Pairing Accepted" to "Tap to start chatting"
            else -> "SpanSend" to "New message received"
        }
        val tone = c.argument<Int>("tone") ?: -1
        val name = if (quiet) null else asset(c)
        val uri = name?.let { soundUri(it) }
        val usage = attrs(call)
        val channelId = if (quiet) "lx_quiet" else "lx_${kind}_${name ?: "silent"}"
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            if (manager.getNotificationChannel(channelId) == null) {
                val category = when (kind) {
                    "call" -> "Incoming Call"
                    "friend" -> "Pairing Request"
                    "approved" -> "Pairing Accepted"
                    else -> "Messages"
                }
                val sound = (if (call) rings else tones).getOrNull(tone) ?: "Silent"
                val label = if (quiet) "Quiet Alerts" else "$category · $sound" +
                    if (c.argument<Boolean>("say") == true) " · Voice" else ""
                val importance = if (quiet) NotificationManager.IMPORTANCE_LOW else NotificationManager.IMPORTANCE_HIGH
                manager.createNotificationChannel(NotificationChannel(channelId, label, importance).apply {
                    setSound(uri, usage)
                    enableVibration(false)
                })
            }
            if (manager.getNotificationChannel(channelId)?.importance == NotificationManager.IMPORTANCE_NONE) return false
            Notification.Builder(host, channelId)
        } else Notification.Builder(host)
            .setPriority(if (quiet) Notification.PRIORITY_LOW else Notification.PRIORITY_HIGH)
            .setSound(uri, usage)
        val intent = destination(host, key)
        val open = PendingIntent.getActivity(host, 11, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        builder.setContentTitle(title).setContentText(body)
            .setCategory(if (call) Notification.CATEGORY_CALL else Notification.CATEGORY_MESSAGE)
            .setVisibility(if (c.argument<Boolean>("lock") == false) Notification.VISIBILITY_SECRET
                            else Notification.VISIBILITY_PUBLIC)
            .setSmallIcon(R.drawable.ic_reminder).setColor(0xff4f46e5.toInt())
            .setContentIntent(open).setAutoCancel(!call).setOngoing(call)
        if (call && Build.VERSION.SDK_INT >= 26) builder.setTimeoutAfter(38500)
        val item = builder.build()
        if (call && uri != null) item.flags = item.flags or Notification.FLAG_INSISTENT
        manager.notify(key, ITEM, item)
        return true
    }
    fun dispose() {
        Membership.forget(this)
        MessageService.changed = null
        host.stopService(service)
        stopRing()
        stopPlayer()
        bridge.setMethodCallHandler(null)
        permission = null
    }
}
