@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.*
import android.media.ImageReader
import android.media.MediaRecorder
import android.os.*
import android.util.Size
import android.view.*
import android.widget.*
import java.io.File
import kotlin.math.*

/** The same native viewfinder serves conversations and Moments. The button
 * owns the gesture until UP, so dragging above it continues to zoom. */
class CaptureActivity:MemberActivity(),TextureView.SurfaceTextureListener {
    private val main=Handler(Looper.getMainLooper())
    private val manager by lazy { getSystemService(CameraManager::class.java) }
    private val moments by lazy { intent.getBooleanExtra("moments",false) }
    private lateinit var finder:TextureView
    private lateinit var shutter:View
    private lateinit var tip:TextView
    private lateinit var flip:TextView
    private var active=false
    private var generation=0
    private var front=false
    private var camera:CameraDevice?=null
    private var session:CameraCaptureSession?=null
    private var display:Surface?=null
    private var photos:ImageReader?=null
    private var recorder:MediaRecorder?=null
    private var repeating:CaptureRequest.Builder?=null
    private lateinit var sensor:Rect
    private var rotation=0
    private var preview=Size(1280,720)
    private var video=preview
    private var maxZoom=1f
    private var zoom=1f
    private var startY=0f
    private var started=0L
    private var down=false
    private var recording=false
    private var mode="opening"
    private var pending:File?=null
    private var closeWhenReady=false
    private val help="Tap for photo, hold for video, slide up to zoom"
    private val path by lazy { File(cacheDir,"capture").apply{mkdirs()} }
    private fun dp(n:Int)=(n*resources.displayMetrics.density).roundToInt()
    private fun circle(color:Int,stroke:Int=0)=GradientDrawable().apply{
        shape=GradientDrawable.OVAL
        setColor(color)
        if(stroke!=0)setStroke(dp(5),stroke)
    }
    override fun openMember(){
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.statusBarColor=Color.BLACK
        window.navigationBarColor=Color.BLACK
        val root=FrameLayout(this).apply{setBackgroundColor(Color.BLACK)}
        finder=TextureView(this)
        finder.surfaceTextureListener=this
        root.addView(finder,FrameLayout.LayoutParams(-1,-1))
        fun text(s:String,sz:Float)=TextView(this).apply{
            text=s;setTextColor(Color.WHITE);textSize=sz;gravity=Gravity.CENTER
            setShadowLayer(5f,0f,1f,Color.BLACK)
        }
        val shade=View(this).apply{background=GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,intArrayOf(Color.TRANSPARENT,0xb0000000.toInt()))}
        root.addView(shade,FrameLayout.LayoutParams(-1,dp(245),Gravity.BOTTOM))
        tip=text(help,14f)
        root.addView(tip,FrameLayout.LayoutParams(-1,dp(42),Gravity.BOTTOM).apply{bottomMargin=dp(145)})
        shutter=View(this).apply{
            contentDescription=help
            setOnTouchListener{_,e->gesture(e)}
        }
        root.addView(shutter,FrameLayout.LayoutParams(dp(82),dp(82),Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply{bottomMargin=dp(44)})
        val exit=text("×",31f).apply{
            background=circle(0x66000000);contentDescription="Cancel"
            setOnClickListener{finish()}
        }
        root.addView(exit,FrameLayout.LayoutParams(dp(48),dp(48),Gravity.BOTTOM or Gravity.LEFT).apply{bottomMargin=dp(61);leftMargin=dp(34)})
        flip=text("Flip",14f).apply{
            background=circle(0x88000000.toInt());contentDescription="Flip camera"
            setOnClickListener{
                if(mode=="ready"&&!down){front=!front;release();open()}
            }
        }
        root.addView(flip,FrameLayout.LayoutParams(dp(52),dp(52),Gravity.BOTTOM or Gravity.RIGHT).apply{bottomMargin=dp(59);rightMargin=dp(32)})
        setContentView(root)
        style(false)
    }
    private fun style(red:Boolean){
        shutter.background=circle(if(red)0xfffb5057.toInt() else Color.WHITE,0x99bfcac9.toInt())
        shutter.scaleX=if(red)1.13f else 1f
        shutter.scaleY=shutter.scaleX
        flip.visibility=if(red)View.INVISIBLE else View.VISIBLE
        if(!red)tip.text=help
    }
    private fun fail(msg:String){
        if(isFinishing||!active)return
        Toast.makeText(this,msg,Toast.LENGTH_SHORT).show()
        finish()
    }
    override fun onResume(){super.onResume();if(!entitled)return;active=true;if(finder.isAvailable)open()}
    override fun onPause(){active=false;release();super.onPause()}
    override fun onSurfaceTextureAvailable(s:SurfaceTexture,w:Int,h:Int){open()}
    override fun onSurfaceTextureSizeChanged(s:SurfaceTexture,w:Int,h:Int){transform()}
    override fun onSurfaceTextureDestroyed(s:SurfaceTexture):Boolean{release();return true}
    override fun onSurfaceTextureUpdated(s:SurfaceTexture){}
    private fun release(){
        generation++
        main.removeCallbacks(longPress);main.removeCallbacks(clock)
        down=false;closeWhenReady=false;mode="opening";repeating=null
        runCatching{session?.close()};session=null
        runCatching{camera?.close()};camera=null
        if(recording)runCatching{recorder?.stop()}
        recording=false
        runCatching{recorder?.release()};recorder=null
        photos?.close();photos=null
        display?.release();display=null
        pending?.delete();pending=null
    }
    private fun transform(){
        val w=finder.width.toFloat()
        val h=finder.height.toFloat()
        if(w<=0||h<=0)return
        val ratio=if(rotation%180==0)preview.width.toFloat()/preview.height else preview.height.toFloat()/preview.width
        val factor=ratio*h/w
        finder.setTransform(Matrix().apply{
            setScale(max(1f,factor),max(1f,1f/factor),w/2,h/2)
        })
    }
    private fun open(){
        if(!entitled || !active || !finder.isAvailable || camera!=null || mode=="loading")return
        mode="loading"
        val gen=++generation
        style(false);tip.text="Opening camera…"
        try{
            val ids=manager.cameraIdList
            val desired=if(front)CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
            val id=ids.firstOrNull{manager.getCameraCharacteristics(it)[CameraCharacteristics.LENS_FACING]==desired}?:ids.first()
            val desc=manager.getCameraCharacteristics(id)
            front=desc[CameraCharacteristics.LENS_FACING]==CameraCharacteristics.LENS_FACING_FRONT
            rotation=desc[CameraCharacteristics.SENSOR_ORIENTATION]?:90
            sensor=desc[CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE]!!
            zoom=1f;maxZoom=(desc[CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM]?:1f).coerceAtLeast(1f)
            val formats=desc[CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP]!!
            fun choose(sizes:Array<Size>,limit:Int):Size{
                val list=sizes.filter{it.width<=limit}
                return list.filter{abs(it.width*9-it.height*16)<32}.maxByOrNull{it.width}
                    ?:list.maxByOrNull{it.width}?:sizes.minBy{it.width}
            }
            preview=choose(formats.getOutputSizes(SurfaceTexture::class.java),1280)
            video=choose(formats.getOutputSizes(MediaRecorder::class.java),1280)
            val jpeg=choose(formats.getOutputSizes(ImageFormat.JPEG),2560)
            val texture=finder.surfaceTexture!!
            texture.setDefaultBufferSize(preview.width,preview.height)
            display=Surface(texture)
            transform()
            photos=ImageReader.newInstance(jpeg.width,jpeg.height,ImageFormat.JPEG,2).also{reader->
                reader.setOnImageAvailableListener({
                    if(gen!=generation || mode!="photo")return@setOnImageAvailableListener
                    val image=it.acquireNextImage()?:return@setOnImageAvailableListener
                    val bytes=image.use{img->val b=img.planes[0].buffer;ByteArray(b.remaining()).also{b.get(it)}}
                    Thread{
                        val file=runCatching{File.createTempFile("shot-", ".jpg",path)}.getOrNull()
                        val ok=file!=null&&runCatching{file.writeBytes(bytes)}.isSuccess
                        main.post{if(gen!=generation||!ok||file==null){
                            file?.delete();if(gen==generation)fail("Failed to save photo — check free storage")
                        }else done(file,false)}
                    }.start()
                },main)
            }
            if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED){fail("Please allow camera permission");return}
            manager.openCamera(id,object:CameraDevice.StateCallback(){
                override fun onOpened(d:CameraDevice){
                    if(gen!=generation||!active){d.close();return}
                    camera=d;configure(false)
                }
                override fun onDisconnected(d:CameraDevice){d.close();if(gen==generation)fail("Camera unavailable")}
                override fun onError(d:CameraDevice,code:Int){onDisconnected(d)}
            },main)
        }catch(_:Exception){fail("Failed to start camera")}
    }
    private fun crop(builder:CaptureRequest.Builder){
        val x=((sensor.width()-sensor.width()/zoom)/2).toInt()
        val y=((sensor.height()-sensor.height()/zoom)/2).toInt()
        builder.set(CaptureRequest.SCALER_CROP_REGION,Rect(sensor).apply{inset(x,y)})
    }
    private fun configure(movie:Boolean){
        val cam=camera?:return
        val gen=generation
        try{
            session?.stopRepeating();session?.close();session=null
            val screen=display!!
            val other=if(movie)recorder!!.surface else photos!!.surface
            cam.createCaptureSession(listOf(screen,other),object:CameraCaptureSession.StateCallback(){
                override fun onConfigureFailed(s:CameraCaptureSession){if(gen==generation)fail("Selected camera unavailable")}
                override fun onConfigured(s:CameraCaptureSession){
                    if(gen!=generation||!active){s.close();return}
                    session=s
                    try{
                        val b=cam.createCaptureRequest(if(movie)CameraDevice.TEMPLATE_RECORD else CameraDevice.TEMPLATE_PREVIEW)
                        b.addTarget(screen)
                        if(movie)b.addTarget(other)
                        crop(b);repeating=b
                        s.setRepeatingRequest(b.build(),null,main)
                        if(movie){
                            recorder!!.start();recording=true;mode="movie"
                            started=SystemClock.elapsedRealtime();main.post(clock)
                            if(closeWhenReady)endMovie()
                        }else{mode="ready";style(false)}
                    }catch(_:Exception){fail("Failed to start capture — please retry")}
                }
            },main)
        }catch(_:Exception){fail("Failed to open viewfinder — please retry")}
    }
    private fun photo(){
        try{
            mode="photo";tip.text="Processing photo…"
            val b=camera!!.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE)
            b.addTarget(photos!!.surface)
            b.set(CaptureRequest.JPEG_ORIENTATION,rotation)
            crop(b)
            session!!.capture(b.build(),object:CameraCaptureSession.CaptureCallback(){
                override fun onCaptureFailed(s:CameraCaptureSession,r:CaptureRequest,e:CaptureFailure){if(s===session)fail("Photo capture failed — please retry")}
            },main)
        }catch(_:Exception){fail("Photo capture failed — please retry")}
    }
    private val longPress=Runnable{
        if(down && mode=="ready"){
            if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
                down=false
                requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO),40)
                Toast.makeText(this,"Allow microphone permission, then hold to record",Toast.LENGTH_SHORT).show()
            }else beginMovie()
        }
    }
    private val clock=object:Runnable{
        override fun run(){
            if(!recording)return
            val sec=(SystemClock.elapsedRealtime()-started)/1000
            if(moments&&sec>=59){endMovie();return}
            tip.text=java.lang.String.format(java.util.Locale.ROOT,"%02d:%02d   %.1f×   Release to stop",sec/60,sec%60,zoom)
            main.postDelayed(this,150)
        }
    }
    private fun gesture(e:MotionEvent):Boolean{
        when(e.actionMasked){
            MotionEvent.ACTION_DOWN->{
                if(mode!="ready")return false
                down=true;startY=e.rawY
                main.postDelayed(longPress,320)
            }
            MotionEvent.ACTION_MOVE->if(down && (mode=="movie"||mode=="starting")){
                val f=((startY-e.rawY)/(finder.height*.52f)).coerceIn(0f,1f)
                zoom=1+(maxZoom-1)*f
                val b=repeating
                if(recording && b!=null)runCatching{crop(b);session?.setRepeatingRequest(b.build(),null,main)}
            }
            MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL->{
                main.removeCallbacks(longPress)
                if(!down)return true
                down=false
                if(e.actionMasked==MotionEvent.ACTION_CANCEL && mode!="ready"){finish();return true}
                when(mode){
                    "ready"->if(e.actionMasked==MotionEvent.ACTION_UP)photo()
                    "starting"->closeWhenReady=true
                    "movie"->endMovie()
                }
            }
        }
        return true
    }
    private fun beginMovie(){
        mode="starting";style(true);tip.text="Starting video…"
        try{
            val dst=File.createTempFile("film-", ".mp4",path)
            pending=dst
            val r=MediaRecorder()
            recorder=r
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setVideoSource(MediaRecorder.VideoSource.SURFACE)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setVideoSize(video.width,video.height)
            r.setVideoEncodingBitRate(if(moments)3200000 else 6000000)
            r.setVideoFrameRate(30)
            r.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioSamplingRate(44100)
            r.setAudioEncodingBitRate(96000)
            r.setOrientationHint(rotation)
            r.setOutputFile(dst.absolutePath)
            if(moments)r.setMaxDuration(59900)
            r.setOnInfoListener{_,what,_->if(what==MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED)endMovie()}
            r.setOnErrorListener{_,_,_->fail("Recording failed — check camera and microphone")}
            r.prepare()
            configure(true)
        }catch(_:Exception){fail("Failed to start recording — check camera and microphone")}
    }
    private fun endMovie(){
        if(!recording || mode!="movie")return
        mode="closing"
        val gen=generation
        main.postDelayed({
            if(gen==generation&&recording){
                recording=false;main.removeCallbacks(clock)
                runCatching{session?.stopRepeating()}
                val ok=runCatching{recorder?.stop()}.isSuccess
                val f=pending
                if(ok&&f!=null&&f.length()>0){pending=null;done(f,true)}
                else fail("Recording too short — please retry")
            }
        },(650-(SystemClock.elapsedRealtime()-started)).coerceAtLeast(0))
    }
    private fun done(file:File,movie:Boolean){
        setResult(RESULT_OK,Intent().putExtra("name",file.name).putExtra("movie",movie))
        finish()
    }
}
