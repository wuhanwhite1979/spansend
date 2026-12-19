@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build

// Only the local, foreground open-call action can start this service. It never
// reopens a microphone on process restart or in response to an incoming ring.
class VoiceService : Service() {
    companion object {
        private const val CHANNEL = "lx_voice_active"
        private const val ITEM = 804
        private const val END = "app.spansend.bridge.END_VOICE"
        private var session: String? = null
        private var action: ((String)->Unit)? = null
        val active:Boolean get()=session!=null
        fun owns(id: String) = session == id

        fun begin(host:Activity, id:String, notify:(String)->Unit) {
            if (!id.startsWith("voice/") || session != null || host.isFinishing ||
                host.checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED) {
                notify("foregroundOnly")
                return
            }
            session=id
            action=notify
            try {
                val request=Intent(host,VoiceService::class.java).putExtra("session",id)
                if (Build.VERSION.SDK_INT>=26) host.startForegroundService(request)
                else host.startService(request)
            } catch (_: Exception) {
                session=null
                action=null
                notify("foregroundOnly")
            }
        }
        fun end(context:Context, id:String) {
            if (!owns(id)) return
            session=null
            action=null
            context.stopService(Intent(context,VoiceService::class.java))
        }
    }

    private var serving: String? = null
    override fun onBind(intent:Intent?) = null
    override fun onStartCommand(intent:Intent?, flags:Int, startId:Int):Int {
        val id=intent?.getStringExtra("session")
        if (id==null || !owns(id)) {
            if(session==null) stopSelf(startId)
            return START_NOT_STICKY
        }
        if (intent.action==END) {
            action?.invoke("hangup")
            return START_NOT_STICKY
        }
        try {
            if (Build.VERSION.SDK_INT>=26) {
                val manager=getSystemService(NotificationManager::class.java)
                manager.createNotificationChannel(NotificationChannel(CHANNEL,"Ongoing Voice Call",
                    NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                    setSound(null,null)
                })
            }
            val builder=if (Build.VERSION.SDK_INT>=26) Notification.Builder(this,CHANNEL)
                        else Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
            val options=PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            val open=PendingIntent.getActivity(this,12,LotusAlerts.destination(this,"ongoing"),options)
            val hangup=PendingIntent.getService(this,id.hashCode(),
                Intent(this,VoiceService::class.java).setAction(END).putExtra("session",id),options)
            val note=builder.setSmallIcon(R.drawable.ic_reminder)
                .setContentTitle("SpanSend · Voice Call Active")
                .setContentText("Tap to return to call")
                .setContentIntent(open)
                .setCategory(Notification.CATEGORY_CALL)
                .setOnlyAlertOnce(true).setOngoing(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .addAction(Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel,"Hang Up",hangup).build())
            if (Build.VERSION.SDK_INT>=31) note.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            if (Build.VERSION.SDK_INT>=30) startForeground(ITEM,note.build(),ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            else startForeground(ITEM,note.build())
            serving=id
        } catch (_:Exception) {
            val callback=action
            end(this,id)
            callback?.invoke("foregroundOnly")
        }
        return START_NOT_STICKY
    }
    override fun onDestroy(){
        val id=serving
        if (id!=null && owns(id)) {
            val callback=action
            session=null
            action=null
            callback?.invoke("foregroundOnly")
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
        BackgroundSession.releaseIfIdle()
        super.onDestroy()
    }
}
