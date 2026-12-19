@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.*
import android.hardware.Camera
import android.os.Bundle
import android.view.*
import android.widget.*
import com.google.zxing.*
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class ScanActivity:MemberActivity(), SurfaceHolder.Callback {
    private lateinit var preview:SurfaceView
    private lateinit var tip:TextView
    private val worker=Executors.newSingleThreadExecutor()
    private val processing=AtomicBoolean(false)
    private var cam:Camera?=null
    private var visible=false
    private var ready=false
    private var last=0L
    private var finished=false
    private val dp get()=resources.displayMetrics.density
    private fun msg(s:String){Toast.makeText(this,s,Toast.LENGTH_LONG).show()}
    override fun openMember(){
        val root=FrameLayout(this)
        root.setBackgroundColor(Color.BLACK)
        preview=SurfaceView(this)
        root.addView(preview,FrameLayout.LayoutParams(-1,-1,Gravity.CENTER))
        root.addView(object:View(this){
            private val pen=Paint(Paint.ANTI_ALIAS_FLAG)
            override fun onDraw(canvas:Canvas){
                val s=minOf(width,height)*0.71f
                val x=(width-s)*0.5f;val y=(height-s)*0.5f
                val box=RectF(x,y,x+s,y+s)
                pen.style=Paint.Style.FILL
                pen.color=0x88041318.toInt()
                val path=Path()
                path.fillType=Path.FillType.EVEN_ODD
                path.addRect(0f,0f,width.toFloat(),height.toFloat(),Path.Direction.CW)
                path.addRoundRect(box,dp*22,dp*22,Path.Direction.CW)
                canvas.drawPath(path,pen)
                pen.style=Paint.Style.STROKE;pen.strokeWidth=2*dp;pen.color=0xff77fbd8.toInt()
                canvas.drawRoundRect(box,dp*22,dp*22,pen)
            }
        },FrameLayout.LayoutParams(-1,-1))
        root.addView(TextView(this).apply{
            text="  ‹  Back";textSize=19f;setTextColor(Color.WHITE);gravity=Gravity.CENTER;setOnClickListener{finish()}
        },FrameLayout.LayoutParams((112*dp).toInt(),(58*dp).toInt(),Gravity.START or Gravity.TOP).apply{topMargin=(34*dp).toInt()})
        tip=TextView(this).apply{text="Align SpanSend QR code inside the frame";textSize=17f;setTextColor(Color.WHITE);gravity=Gravity.CENTER}
        root.addView(tip,FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM).apply{bottomMargin=(90*dp).toInt()})
        setContentView(root)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        preview.holder.addCallback(this)
        if(!allowed())requestPermissions(arrayOf(Manifest.permission.CAMERA),882)
    }
    private fun allowed()=checkSelfPermission(Manifest.permission.CAMERA)==PackageManager.PERMISSION_GRANTED
    override fun onRequestPermissionsResult(code:Int,ps:Array<out String>,rs:IntArray){
        super.onRequestPermissionsResult(code,ps,rs)
        if(code==882){
            if(!allowed()){msg("Please allow camera permission for SpanSend in Settings");finish()}
            else start()
        }
    }
    override fun surfaceCreated(holder:SurfaceHolder){ready=true;start()}
    override fun surfaceDestroyed(holder:SurfaceHolder){ready=false;release()}
    override fun surfaceChanged(holder:SurfaceHolder,format:Int,w:Int,h:Int){}
    override fun onResume(){super.onResume();if(!entitled)return;visible=true;start()}
    override fun onPause(){visible=false;release();super.onPause()}
    override fun onDestroy(){worker.shutdownNow();super.onDestroy()}
    private fun release(){
        val c=cam?:return;cam=null
        runCatching{c.setPreviewCallback(null);c.stopPreview()};runCatching{c.release()}
    }
    private fun start(){
        if(!entitled||!ready||!visible||!allowed()||cam!=null||finished)return
        try{
            val c=Camera.open()
            cam=c
            val info=Camera.CameraInfo()
            val index=(0 until Camera.getNumberOfCameras()).firstOrNull{Camera.getCameraInfo(it,info);info.facing==Camera.CameraInfo.CAMERA_FACING_BACK}?:0
            Camera.getCameraInfo(index,info)
            val rot=(info.orientation-90*windowManager.defaultDisplay.rotation+360)%360
            c.setDisplayOrientation(rot)
            val p=c.parameters
            val sz=p.supportedPreviewSizes.minByOrNull{kotlin.math.abs(it.width-1280)+kotlin.math.abs(it.height-720)}!!
            p.setPreviewSize(sz.width,sz.height)
            p.previewFormat=ImageFormat.NV21
            if(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE in p.supportedFocusModes)p.focusMode=Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE
            c.parameters=p
            val container=preview.parent as View
            val rw=if(rot%180!=0)sz.height else sz.width
            val rh=if(rot%180!=0)sz.width else sz.height
            val scale=maxOf(container.width.toFloat()/rw,container.height.toFloat()/rh)
            if(scale>0)preview.layoutParams=FrameLayout.LayoutParams((scale*rw).toInt(),(scale*rh).toInt(),Gravity.CENTER)
            c.setPreviewDisplay(preview.holder)
            c.setPreviewCallback{frame,_->
                val at=android.os.SystemClock.uptimeMillis()
                if(frame!=null && at-last>220 && processing.compareAndSet(false,true)){
                    last=at
                    worker.execute{
                        try {
                            val input=PlanarYUVLuminanceSource(frame,sz.width,sz.height,0,0,sz.width,sz.height,false)
                            val code=QRCodeReader().decode(BinaryBitmap(HybridBinarizer(input))).text
                            runOnUiThread{
                                if(!finished&&visible){
                                    if(Regex("^LX3:[a-zA-Z0-9]{1,11}:[a-zA-Z0-9_-]{43}$").matches(code)){
                                        finished=true
                                        setResult(RESULT_OK,Intent().putExtra("value",code));finish()
                                    }else tip.text="Unrecognized SpanSend QR code"
                                }
                            }
                        }catch(_:Exception){}finally{processing.set(false)}
                    }
                }
            }
            c.startPreview()
        }catch(_:Exception){release();msg("Failed to open camera — check permissions");finish()}
    }
}
