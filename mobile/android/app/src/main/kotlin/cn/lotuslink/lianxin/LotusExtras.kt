@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.graphics.*
import android.media.MediaMetadataRetriever
import android.view.Gravity
import android.view.WindowManager
import android.widget.*
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest

private fun movie(a:Activity,key:String):File{
    require(Regex("^[A-Za-z0-9_-]{43}\\.[A-Za-z0-9_-]{20}$").matches(key))
    return File(File(a.filesDir,"reels").apply{mkdirs()},"$key.mp4")
}
private fun qr(s:String):ByteArray{
    require(s.length<96)
    val b=QRCodeWriter().encode(s,BarcodeFormat.QR_CODE,720,720,mapOf(
        EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M,EncodeHintType.MARGIN to 4))
    val pixels=IntArray(b.width*b.height){if(b[it%b.width,it/b.width])0xff092f35.toInt() else Color.WHITE}
    val img=Bitmap.createBitmap(pixels,b.width,b.height,Bitmap.Config.ARGB_8888)
    val bytes=ByteArrayOutputStream()
    img.compress(Bitmap.CompressFormat.PNG,100,bytes)
    img.recycle()
    return bytes.toByteArray()
}
class LotusExtras(private val a:Activity){
    private var result:MethodChannel.Result?=null
    private var image:ByteArray?=null
    private var session:Any?=null
    fun handle(c:MethodCall,r:MethodChannel.Result){
        if(result!=null){r.error("BUSY","Finish the current action first",null);return}
        session = Membership.session
        try{
            when(c.method){
                "qr"->{r.success(qr(c.argument<String>("text")!!));return}
                "watch"->{
                    val id=c.argument<String>("clip")!!
                    require(movie(a,id).exists())
                    a.startActivity(Intent(a,MovieActivity::class.java).putExtra("clip",id))
                    r.success(null);return
                }
                "scan"->{
                    result=r;a.startActivityForResult(Intent(a,ScanActivity::class.java),712)
                }
                "saveQr"->{
                    image=c.argument<ByteArray>("data")!!
                    result=r
                    a.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply{
                        type="image/png";addCategory(Intent.CATEGORY_OPENABLE);putExtra(Intent.EXTRA_TITLE,"SpanSend-QR.png")
                    },713)
                }
            }
        }catch(e:Exception){result=null;image=null;r.error("OPEN","Failed to open — please retry",null)}
    }
    fun returned(code:Int,status:Int,data:Intent?):Boolean{
        if(code !in 712..713)return false
        val r=result?:return true
        val bytes=image;image=null
        result=null
        val owner=session
        session=null
        if(!Membership.permits(owner) || status!=Activity.RESULT_OK){r.success(null);return true}
        if(code==712){r.success(data?.getStringExtra("value"));return true}
        val uri=data?.data
        if(uri==null||uri.scheme!="content"){r.error("FILE","Failed to read file",null);return true}
        Thread{
            try{
                if(code==713){
                    check(Membership.permits(owner))
                    a.contentResolver.openOutputStream(uri,"w")!!.use{check(Membership.permits(owner));it.write(bytes!!)}
                    a.runOnUiThread{r.success(true)};return@Thread
                }
                error("action")
            }catch(e:Throwable){
                val msg=when {
                    e.message?.startsWith("Video exceeds")==true || e.message?.startsWith("Video must be")==true ->e.message
                    code==713->"Failed to save — please retry"
                    else->"Failed to read video — choose another file"
                }
                a.runOnUiThread{r.error("FILE",msg,null)}
            }
        }.start()
        return true
    }
}
internal fun readMomentVideo(a:Activity,id:String,uri:android.net.Uri, owner:Any):Map<String,Any>{
    val dst=movie(a,id)
    val part=File(dst.path+".picking")
    try{
        val md=MessageDigest.getInstance("SHA-256")
        a.contentResolver.openInputStream(uri)!!.use{src->
            part.outputStream().use{out->
                val buf=ByteArray(65536)
                var count=0
                while(true){
                    val n=src.read(buf)
                    if(n<0)break
                    check(Membership.permits(owner))
                    count+=n
                    if(count>32*1024*1024)throw IllegalArgumentException("Video exceeds 32 MB — choose a shorter clip")
                    md.update(buf,0,n);out.write(buf,0,n)
                }
            }
        }
        val retriever=MediaMetadataRetriever()
        val duration:Long
        val thumb=ByteArrayOutputStream()
        try{
            retriever.setDataSource(part.absolutePath)
            duration=retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?:0L
            if(duration>60000)throw IllegalArgumentException("Video must be 60 seconds or shorter")
            if(duration<1L||retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)!="yes")error("metadata")
            val b=if(android.os.Build.VERSION.SDK_INT>=27){
                retriever.getScaledFrameAtTime(0,MediaMetadataRetriever.OPTION_CLOSEST_SYNC,640,640)
            }else retriever.getFrameAtTime(0,MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            requireNotNull(b)
            val scale=minOf(1.0,540.0/maxOf(b.width,b.height))
            val bmp=Bitmap.createScaledBitmap(b,(b.width*scale).toInt().coerceAtLeast(1),(b.height*scale).toInt().coerceAtLeast(1),true)
            for(quality in listOf(76,55,35)){
                thumb.reset();bmp.compress(Bitmap.CompressFormat.JPEG,quality,thumb)
                if(thumb.size()<=82000)break
            }
            require(thumb.size()<196608)
        }finally{retriever.release()}
        if(dst.exists()||!part.renameTo(dst))error("save")
        val out=mapOf("length" to dst.length(),"sha" to md.digest().joinToString(""){"%02x".format(it.toInt() and 255)},
            "duration" to duration,"thumb" to thumb.toByteArray())
        return out
    }finally{part.delete()}

}
class MovieActivity:MemberActivity(){
    private lateinit var view:VideoView
    private var resumeAt=0
    override fun openMember(){
        val key=intent.getStringExtra("clip")?:run{finish();return}
        val file=if(intent.getBooleanExtra("attachment",false))attachment(this,key) else movie(this,key)
        if(!file.isFile){finish();return}
        val dp=resources.displayMetrics.density
        val root=FrameLayout(this)
        root.setBackgroundColor(Color.BLACK)
        root.setPadding(0,(dp*42).toInt(),0,(dp*36).toInt())
        view=VideoView(this)
        root.addView(view,FrameLayout.LayoutParams(-1,-1,Gravity.CENTER))
        val controls=MediaController(this)
        controls.setAnchorView(view)
        view.setMediaController(controls)
        root.addView(TextView(this).apply{
            text="  ‹  Back  ";textSize=18f;setTextColor(Color.WHITE);gravity=Gravity.CENTER;setOnClickListener{finish()}
            setBackgroundColor(0x65000000)
        },FrameLayout.LayoutParams(-2,(48*dp).toInt(),Gravity.TOP or Gravity.START))
        setContentView(root)
        view.setOnErrorListener{_,_,_->Toast.makeText(this,"This device cannot play this video format",Toast.LENGTH_SHORT).show();finish();true}
        view.setOnCompletionListener{controls.show(0)}
        view.setOnPreparedListener{if(entitled){if(resumeAt>0)view.seekTo(resumeAt);view.start()}else finish()}
        view.setVideoPath(file.absolutePath)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }
    override fun onPause(){if(::view.isInitialized){resumeAt=view.currentPosition;view.pause()};super.onPause()}
    override fun onDestroy(){if(::view.isInitialized)view.stopPlayback();super.onDestroy()}
}
