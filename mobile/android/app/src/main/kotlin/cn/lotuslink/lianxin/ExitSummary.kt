package cn.lotuslink.lianxin

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Summaries stay local. Stack inspection runs only on explicit diagnosis. */
internal object ExitSummary {
    @Volatile private var lastStop = 0L
    fun stopped() { lastStop = System.currentTimeMillis() }

    private fun prefs(app: Context) = app.getSharedPreferences("lotus.lifecycle", Context.MODE_PRIVATE)
    fun notedBack(app: Context) {
        prefs(app).edit().putLong("back", System.currentTimeMillis()).apply()
    }

    fun read(app: Context): String {
        val fmt = SimpleDateFormat("MM-dd HH:mm:ss", Locale.CHINA)
        val back = prefs(app).getLong("back", 0)
        val backText = if (back == 0L) "None" else fmt.format(Date(back))
        val last = if (Build.VERSION.SDK_INT >= 30) runCatching {
            val entries = app.getSystemService(ActivityManager::class.java)
                .getHistoricalProcessExitReasons(app.packageName, 0, 18)
            val entry=entries.firstOrNull{it.processName==app.packageName}
            val crash=entries.firstOrNull {
                it.processName==app.packageName &&
                    it.reason==ApplicationExitInfo.REASON_CRASH_NATIVE
            }
            val summary=if(crash==null) "" else {
                val details=if(Build.VERSION.SDK_INT>=31)runCatching {
                    crash.traceInputStream?.use { CrashModules.read(it) }
                }.getOrNull() else null
                "\nLast native crash: ${fmt.format(Date(crash.timestamp))}\n" +
                    (details?.takeIf{it.isNotBlank()} ?: "No module details returned")
            }
            val reason=
            if (entry == null) "No system exit records" else {
                val why = when (entry.reason) {
                    ApplicationExitInfo.REASON_CRASH -> "App crash"
                    ApplicationExitInfo.REASON_CRASH_NATIVE -> "Native crash"
                    ApplicationExitInfo.REASON_ANR -> "ANR (Not Responding)"
                    ApplicationExitInfo.REASON_LOW_MEMORY -> "Low memory"
                    ApplicationExitInfo.REASON_USER_REQUESTED -> "User or system requested"
                    ApplicationExitInfo.REASON_USER_STOPPED -> "Stopped by user"
                    ApplicationExitInfo.REASON_EXIT_SELF -> "Normal process exit"
                    ApplicationExitInfo.REASON_SIGNALED -> "Signal (${entry.status})"
                    ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "Initialization failure"
                    16 -> "App updated"
                    else -> "Other (${entry.reason})"
                }
                "${fmt.format(Date(entry.timestamp))}  $why"
            }
            reason + summary
        }.getOrDefault("No records returned") else "Requires Android 11+"
        val lastBackground = lastStop
        val stoppedAt = if (lastBackground == 0L) "None" else fmt.format(Date(lastBackground))
        return "Last backgrounded: $stoppedAt\nLast back-exit: $backText\nPrevious exit: $last"
    }
}
