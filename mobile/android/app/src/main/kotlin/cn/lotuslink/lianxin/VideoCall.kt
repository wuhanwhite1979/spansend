@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.app.Activity
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.view.TextureRegistry
import org.webrtc.*

// Separate from the incoming ringtone: the caller uses the communication
// audio route and volume. Do not request focus by changing the user's volume.
class CallProgress(private val host: Activity, private val audio: AudioManager) {
    private val main = Handler(Looper.getMainLooper())
    private val expire = Runnable { stop() }
    private var owner: String? = null
    private var player: MediaPlayer? = null
    private var mode = AudioManager.MODE_NORMAL
    private var stream = AudioManager.USE_DEFAULT_STREAM_TYPE
    fun start(id: String, ringing: Boolean) {
        stop()
        if (host.isFinishing || host.isDestroyed) return
        owner = id
        mode = audio.mode
        stream = host.volumeControlStream
        try {
            audio.mode = AudioManager.MODE_IN_COMMUNICATION
            host.volumeControlStream = AudioManager.STREAM_VOICE_CALL
            val sound = if (ringing) R.raw.lx_ringback else R.raw.lx_dial
            val p = MediaPlayer()
            player = p
            p.setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
            host.resources.openRawResourceFd(sound).use {
                p.setDataSource(it.fileDescriptor,it.startOffset,it.length)
            }
            p.isLooping = true
            p.setOnPreparedListener { if (player === it) it.start() }
            p.setOnErrorListener { mp,_,_ -> if (player === mp) stop(); true }
            p.prepareAsync()
            main.postDelayed(expire,39000)
        } catch (_: Exception) {
            stop()
        }
    }
    fun stop(id: String? = null) {
        if (owner == null || id != null && owner != id) return
        owner = null
        main.removeCallbacks(expire)
        player?.release()
        player = null
        runCatching { host.volumeControlStream = stream; audio.mode = mode }
    }
}

// Flutter displays two independent GPU textures. Only the texture id and
// aspect ratio cross the method channel; never send camera frames via Dart.
private class VideoOutput(
    registry: TextureRegistry,
    context: EglBase.Context,
    private val track: VideoTrack,
    label: String,
    mirror: Boolean,
    private val resize: (Long,Int,Int)->Unit
) : VideoSink {
    private val entry = registry.createSurfaceTexture()
    private val surface = entry.surfaceTexture()
    private val renderer = EglRenderer("Lotus-$label")
    private var width = 0
    private var height = 0
    private var closed = false
    init {
        try {
            renderer.init(context, EglBase.CONFIG_PLAIN, GlRectDrawer())
            renderer.setMirror(mirror)
            renderer.createEglSurface(surface)
            track.addSink(this)
        } catch (e: Exception) {
            renderer.release()
            entry.release()
            throw e
        }
    }
    fun mirror(on: Boolean) = renderer.setMirror(on)
    @Synchronized override fun onFrame(frame: VideoFrame) {
        if (closed) return
        val w = frame.rotatedWidth
        val h = frame.rotatedHeight
        if (w <= 0 || h <= 0) return
        if (w != width || h != height) {
            surface.setDefaultBufferSize(w,h)
            width = w
            height = h
            resize(entry.id(),w,h)
        }
        renderer.onFrame(frame)
    }
    fun close() {
        synchronized(this) { closed = true }
        runCatching { track.removeSink(this) }
        renderer.release()
        entry.release()
    }
}

class VideoCall(
    private val host: Activity,
    private val registry: TextureRegistry,
    private val egl: EglBase.Context,
    private val event: (String, Map<String,Any>)->Unit
) {
    private val main = Handler(Looper.getMainLooper())
    private var capture: CameraVideoCapturer? = null
    private var source: VideoSource? = null
    private var helper: SurfaceTextureHelper? = null
    private var track: VideoTrack? = null
    private var self: VideoOutput? = null
    private var peer: VideoOutput? = null
    private var enabled = false
    private var closed = false
    private var switching = false
    private fun post(work:()->Unit) { main.post { if (!closed) work() } }
    private fun notify(kind:String, data:Map<String,Any> = emptyMap()) = event(kind,data)
    private fun report(local:Boolean, id:Long, w:Int, h:Int) = post {
        notify("texture",mapOf("local" to local,"texture" to id,"width" to w,"height" to h))
    }
    private val cameraEvents = object : CameraVideoCapturer.CameraEventsHandler {
        override fun onCameraError(message:String) = failed()
        override fun onCameraDisconnected() = failed()
        override fun onCameraFreezed(message:String) = failed()
        override fun onCameraOpening(name:String) {}
        override fun onFirstFrameAvailable() {}
        override fun onCameraClosed() {}
    }
    private fun failed() = post {
        if (enabled) {
            runCatching { camera(false) }
            notify("cameraFailed")
        }
    }
    fun start(f: PeerConnectionFactory, pc: PeerConnection) {
        val detector:CameraEnumerator =
            if (Camera2Enumerator.isSupported(host)) Camera2Enumerator(host)
            else Camera1Enumerator(true)
        val names = detector.deviceNames
        val name = names.firstOrNull { detector.isFrontFacing(it) }
            ?: names.firstOrNull() ?: error("camera missing")
        val front = detector.isFrontFacing(name)
        val cam = detector.createCapturer(name,cameraEvents) ?: error("camera unavailable")
        capture = cam
        val helper = SurfaceTextureHelper.create("LotusCapture",egl) ?: error("camera thread")
        this.helper = helper
        val input = f.createVideoSource(false)
        source = input
        cam.initialize(helper,host.applicationContext,input.capturerObserver)
        val video = f.createVideoTrack("camera",input)
        track = video
        check(pc.addTrack(video,listOf("lotus")) != null)
        self = VideoOutput(registry,egl,video,"local",front) { id,w,h->report(true,id,w,h) }
        camera(true)
        host.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }
    fun route(mobile:Boolean){
        // Keep the same camera and texture; ask the WebRTC source to scale
        // down before encoding when the default network is cellular.
        if(mobile)source?.adaptOutputFormat(640,360,18)
        else source?.adaptOutputFormat(960,540,24)
    }
    fun attach(remote:VideoTrack) {
        if (closed) return
        peer?.close()
        peer = VideoOutput(registry,egl,remote,"remote",false) { id,w,h->report(false,id,w,h) }
    }
    fun camera(on:Boolean) {
        if (closed || enabled == on) return
        val cam = capture ?: error("camera")
        if (on) {
            cam.startCapture(960,540,24)
            track?.setEnabled(true)
            enabled = true
        } else {
            enabled = false
            track?.setEnabled(false)
            cam.stopCapture()
        }
    }
    fun flip() {
        if (closed || !enabled || switching) return
        switching = true
        capture?.switchCamera(object : CameraVideoCapturer.CameraSwitchHandler {
            override fun onCameraSwitchDone(front:Boolean) = post {
                switching = false
                self?.mirror(front)
            }
            override fun onCameraSwitchError(message:String) = post {
                switching = false
                notify("switchFailed")
            }
        })
    }
    fun close() {
        if (closed) return
        closed = true
        host.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        runCatching { self?.close() }
        runCatching { peer?.close() }
        runCatching { capture?.stopCapture() }
        runCatching { capture?.dispose() }
        runCatching { track?.dispose() }
        runCatching { source?.dispose() }
        runCatching { helper?.dispose() }
    }
}
