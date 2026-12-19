package cn.lotuslink.lianxin

import android.content.Intent
import android.content.Context
import android.content.ActivityNotFoundException
import android.provider.MediaStore
import android.os.Build
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayOutputStream
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Android may destroy a stopped Activity even while its foreground service
// is running. Keep exactly one authenticated engine and its existing WebRTC
// channels across this boundary, but never a reference to the old Activity.
internal class BackgroundSession(
    val engine: FlutterEngine, val alerts: LotusAlerts, val rtc: LotusRtc
) {
    companion object {
        var held: BackgroundSession? = null
        fun releaseIfIdle() {
            if (MessageService.running || VoiceService.active) return
            val session = held ?: return
            held = null
            session.alerts.dispose()
            session.rtc.shutdown()
            session.engine.destroy()
        }
    }
}

class MainActivity : FlutterActivity() {
    private val transfers by lazy { LotusFiles(this) }
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT >= 26 && rtc?.hasVideo()==true &&
            packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            runCatching {
                rtc?.pip(true)
                val params = android.app.PictureInPictureParams.Builder()
                    .setAspectRatio(android.util.Rational(3,4)).build()
                if(!enterPictureInPictureMode(params))rtc?.pip(false)
            }.onFailure {rtc?.pip(false)}
        }
    }
    override fun onPictureInPictureModeChanged(active:Boolean, config:android.content.res.Configuration){
        super.onPictureInPictureModeChanged(active,config)
        rtc?.pip(active)
    }
    fun finishPip(){
        if (Build.VERSION.SDK_INT >= 26 && isInPictureInPictureMode) moveTaskToBack(true)
    }
    private var keepSession = false
    private var attachedEngine: FlutterEngine? = null
    override fun provideFlutterEngine(context:Context):FlutterEngine? = BackgroundSession.held?.engine
    override fun shouldDestroyEngineWithHost():Boolean = !keepSession

    private var alerts: LotusAlerts? = null
    private var directEntry = false
    // Only pass local decisions to Dart, never external launcher extras.
    override fun getDartEntrypointArgs(): List<String> =
        if (directEntry) listOf("direct-entry") else emptyList()

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        val clean = LotusAlerts.launcher(this, intent)
        directEntry = savedInstanceState != null || clean.action != Intent.ACTION_MAIN
        setIntent(clean)
        super.onCreate(savedInstanceState)
    }
    override fun onNewIntent(intent: Intent) {
        val clean = LotusAlerts.launcher(this, intent)
        super.onNewIntent(clean)
        setIntent(clean)
        alerts?.newIntent(clean)
    }
    override fun onResume() {
        super.onResume()
        rtc?.resumed()
        if(Build.VERSION.SDK_INT>=26 && !isInPictureInPictureMode)rtc?.pip(false)
        alerts?.resume(true)
    }
    override fun onPause() {
        alerts?.resume(false)
        super.onPause()
    }
    private var rtc: LotusRtc? = null
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        if(requestCode==LotusAlerts.PERMISSION)alerts?.permissionResult()
        if(requestCode==LotusFiles.PERMISSION)transfers.permission()
        if(requestCode==671)rtc?.answerPermission()
    }
    override fun onStop() {
        ExitSummary.stopped()
        rtc?.stopMedia()
        super.onStop()
    }
    override fun onDestroy() {
        transfers.detach()
        val engine = attachedEngine
        val calls = rtc
        val notices = alerts
        if (!isFinishing && (MessageService.running || VoiceService.active) &&
            engine != null && calls != null && notices != null) {
            keepSession = true
            native?.setMethodCallHandler(null)
            pending?.success(null)
            pending=null
            notices.detach()
            calls.detach()
            BackgroundSession.held = BackgroundSession(engine,notices,calls)
        } else {
            notices?.dispose()
            calls?.shutdown()
        }
        native=null
        attachedEngine=null
        alerts=null
        rtc=null
        super.onDestroy()
    }
    private var native:MethodChannel? = null
    private val extras by lazy { LotusExtras(this) }
    private var pending: MethodChannel.Result? = null
    private var photoSession: Any? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        attachedEngine=engine
        val existing = BackgroundSession.held
        if (existing != null && existing.engine === engine) {
            BackgroundSession.held=null
            rtc=existing.rtc.also { it.attach(this) }
            alerts=existing.alerts.also { it.attach(this) }
        } else {
            alerts=LotusAlerts(this,engine.dartExecutor.binaryMessenger)
            rtc=LotusRtc(this,engine.dartExecutor.binaryMessenger,engine.renderer)
        }
        native=MethodChannel(engine.dartExecutor.binaryMessenger,"lotus/native")
        native?.setMethodCallHandler { call, result ->
            when (call.method) {
                "attachment","exportAttachment","watchAttachment","storage"->transfers.handle(call,result)
                "qr", "scan", "saveQr", "watch" -> extras.handle(call,result)
                "folder" -> result.success(filesDir.absolutePath)
                "avatarJpeg" -> {
                    val token = Membership.session
                    val input=call.argument<ByteArray>("data")
                    val x=call.argument<Double>("x")?:0.0
                    val y=call.argument<Double>("y")?:0.0
                    val scale=call.argument<Double>("scale")?:1.0
                    Thread {
                        try {
                            require(input!=null && input.size in 1..196608)
                            val src=BitmapFactory.decodeByteArray(input,0,input.size)?:error("Failed to decode image")
                            val d=minOf(src.width,src.height)
                            val side=(scale*d).toInt().coerceIn(1,d)
                            val left=(x*d).toInt().coerceIn(0,src.width-side)
                            val top=(y*d).toInt().coerceIn(0,src.height-side)
                            val square=Bitmap.createBitmap(src,left,top,side,side)
                            val img=Bitmap.createScaledBitmap(square,224,224,true)
                            val buf=ByteArrayOutputStream()
                            for(quality in listOf(88,76,58,40,25)){
                                buf.reset()
                                require(img.compress(Bitmap.CompressFormat.JPEG,quality,buf))
                                if(buf.size()<=24576)break
                            }
                            require(buf.size() in 1..24576)
                            val data=buf.toByteArray()
                            runOnUiThread{result.success(if (Membership.permits(token)) data else null)}
                        }catch(e:Exception){runOnUiThread{result.error("AVATAR","Failed to save avatar",null)}}
                    }.start()
                }
                "photo" -> if(pending!=null) result.success(null) else {
                    pending=result
                    photoSession=Membership.session
                    if (!pickFromAlbum()) {
                        pending=null
                        result.error("PHOTO","No gallery app found on this device",null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
    // Ask only for the selected photo. No permission to read the whole gallery.
    private fun pickFromAlbum(): Boolean {
        val images = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val options = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= 30) {
            // Also try the modular photo picker on Android 11 and 12.
            options.add(Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*"))
        }
        options.add(Intent(Intent.ACTION_PICK).setDataAndType(images, "image/*"))
        options.add(Intent(Intent.ACTION_PICK).setType("image/*"))
        options.add(Intent(Intent.ACTION_PICK, images))
        for (intent in options) {
            try {
                startActivityForResult(intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),997)
                return true
            } catch (_: ActivityNotFoundException) {
                continue
            } catch (_: SecurityException) {
                continue
            }
        }
        return false
    }
    @Deprecated("Activity response")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?) {
        if(transfers.returned(requestCode,resultCode,data))return
        if(extras.returned(requestCode,resultCode,data))return
        if (requestCode!=997) {super.onActivityResult(requestCode,resultCode,data);return}
        val reply=pending ?: return
        pending=null
        val u=data?.data
        val token = photoSession
        photoSession = null
        if(!Membership.permits(token) || resultCode!=RESULT_OK || u==null || u.scheme!="content"){reply.success(null);return}
        Thread {
            try {
                val bytes=readPhoto(u)
                runOnUiThread{reply.success(if (Membership.permits(token)) bytes else null)}
            }catch(e:Exception){runOnUiThread{reply.error("PHOTO","Failed to read photo",null)}}
        }.start()
    }
    fun readPhoto(u:android.net.Uri):ByteArray{
        val opts=BitmapFactory.Options()
        opts.inJustDecodeBounds=true
        contentResolver.openInputStream(u)!!.use { BitmapFactory.decodeStream(it,null,opts) }
        val dim=maxOf(opts.outHeight,opts.outWidth)
        require(dim in 1..50000)
        opts.inJustDecodeBounds=false
        while(dim/opts.inSampleSize.coerceAtLeast(1)>1360) opts.inSampleSize=opts.inSampleSize.coerceAtLeast(1)*2
        var b=contentResolver.openInputStream(u)!!.use { BitmapFactory.decodeStream(it,null,opts) } ?: error("Unsupported image format")
        val ori=runCatching{contentResolver.openInputStream(u)!!.use {
            ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION,1)
        }}.getOrDefault(1)
        if(ori in 2..8){
            val m=Matrix()
            m.setRotate(when(ori) {3,4 -> 180f; 5,6 -> 90f; 7,8 -> 270f; else -> 0f})
            if(ori in listOf(2,4,5,7))m.postScale(-1f,1f)
            b=Bitmap.createBitmap(b,0,0,b.width,b.height,m,true)
        }
        val stream=ByteArrayOutputStream()
        do {
            stream.reset()
            b.compress(Bitmap.CompressFormat.JPEG,81,stream)
            if(stream.size()<=192*1024)break
            b=Bitmap.createScaledBitmap(b,(b.width*.76).toInt().coerceAtLeast(1),(b.height*.76).toInt().coerceAtLeast(1),true)
        }while(true)
        return stream.toByteArray()
    }
}
