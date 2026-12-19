@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.media.AudioManager
import android.media.MediaRecorder
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.*
import io.flutter.view.TextureRegistry
import org.webrtc.*
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer

class LotusRtc(initial: android.content.Context, messenger: BinaryMessenger, private val textures: TextureRegistry) {
    private val app=initial.applicationContext
    private val relay=CallRelay(app)
    private var bound:Activity?=initial as? Activity
    private val activity:Activity get()=checkNotNull(bound)
    fun attach(next:Activity) {
        bound=next
        progress=CallProgress(next,audio)
    }
    fun detach(){
        permission?.success(false)
        permission=null
        progress?.stop()
        progress=null
        bound=null
    }
    private val ch=MethodChannel(messenger,"lotus/rtc")
    private val handler=Handler(Looper.getMainLooper())
    private val links=mutableMapOf<String,Link>()
    private val audio=app.getSystemService(Activity.AUDIO_SERVICE) as AudioManager
    private var factory: PeerConnectionFactory?=null
    private var progress:CallProgress?=bound?.let { CallProgress(it,audio) }
    private var videoFactory:PeerConnectionFactory?=null
    private var egl:EglBase?=null
    private var wantsCamera=false
    private var permission:MethodChannel.Result?=null
    private val note=File(app.cacheDir,"voice-send.m4a")
    private val sound=File(app.cacheDir,"voice-play.m4a")
    private var recorder:MediaRecorder?=null
    private var player:MediaPlayer?=null
    private var priorMode=0
    private var priorSpeaker=false
    private var stopped=false
    private var background=bound==null
    // Follow the default route even when background notifications are off.
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private val monitor = object : ConnectivityManager.NetworkCallback() {
        private var route: Network? = connectivity.activeNetwork
        override fun onLost(network: Network) {
            if (route == network) route = null
        }
        override fun onAvailable(network: Network) {
            if (route == network) return
            route = network
            handler.post {
                if (!stopped) {
                    links.values.filter{it.camera}.forEach{it.adaptRoute()}
                    ch.invokeMethod("event", mapOf("event" to "network"))
                }
            }
        }
    }
    fun hasVideo() = links.values.any { it.camera && it.established }
    fun pip(active:Boolean){
        ch.invokeMethod("event",mapOf("event" to "pip", "active" to active))
    }
    fun resumed(){background=false}
    private fun permitted()=activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO)==PackageManager.PERMISSION_GRANTED
    private fun cameraPermitted()=activity.checkSelfPermission(Manifest.permission.CAMERA)==PackageManager.PERMISSION_GRANTED
    fun answerPermission(){
        permission?.success(permitted()&&(!wantsCamera||cameraPermitted()))
        permission=null
        wantsCamera=false
    }
    private fun lockMember() {
        val wasBackground = background
        runCatching { stopMedia(false) }
        for (link in links.values.toList()) runCatching { link.end() }
        background = wasBackground
    }

    init {
        Membership.watch(this, ::lockMember)
        runCatching { connectivity.registerDefaultNetworkCallback(monitor) }
        ch.setMethodCallHandler { call, result ->
            if (call.method=="memberLock") {
                lockMember()
                result.success(null)
                return@setMethodCallHandler
            }
            if (!Membership.ready && call.method !in listOf("drop","stop","stopDial","finishRecord","cancelTranscript")) {
                result.error("MEMBER","Session unavailable",null)
                return@setMethodCallHandler
            }
            try {
                val id=call.argument<String>("id")?:""
                val link=links[id]
                when(call.method){
                    "relayInfo"->result.success(relay.info())
                    "relaySave"->{
                        relay.save(call.argument<String>("urls")?:"",call.argument<String>("user")?:"",call.argument<String>("password")?:"")
                        result.success(true)
                    }
                    "share"->{
                        val i=Intent(Intent.ACTION_SEND).apply{type="text/plain";putExtra(Intent.EXTRA_TEXT,call.argument<String>("text"))}
                        activity.startActivity(Intent.createChooser(i,"Share SpanSend ID"));result.success(null)
                    }
                    "mic"->{
                        val video=call.argument<Boolean>("video")==true
                        val missing=mutableListOf<String>()
                        if(!permitted())missing.add(Manifest.permission.RECORD_AUDIO)
                        if(video&&!cameraPermitted())missing.add(Manifest.permission.CAMERA)
                        when {
                            missing.isEmpty()->result.success(true)
                            permission!=null->result.success(false)
                            else->{
                                wantsCamera=video
                                permission=result
                                activity.requestPermissions(missing.toTypedArray(),671)
                            }
                        }
                    }
                    "dial"->{
                        if(links.values.none{it.voice}&&recorder==null){
                            stopPlayer()
                            progress?.start(id,call.argument<Boolean>("ringing")==true)
                        }
                        result.success(null)
                    }
                    "stopDial"->{progress?.stop(id);result.success(null)}
                    "camera"->{
                        val video=link?.video ?: error("video")
                        video.camera(call.argument<Boolean>("on")==true)
                        result.success(true)
                    }
                    "flip"->{
                        link?.video?.flip()
                        result.success(null)
                    }
                    "voiceLevel"->result.success(runCatching { recorder?.maxAmplitude?:0 }.getOrDefault(0))
                    "transcribe"->{
                        result.error("UNSUPPORTED","Offline speech-to-text is omitted in this lightweight build",null)
                    }
                    "cancelTranscript"->{result.success(null)}
                    "startRecord"->{
                        check(permitted()&&links.values.none{it.voice}&&recorder==null)
                        stopPlayer()
                        val r=MediaRecorder()
                        recorder=r
                        try{
                            r.setAudioSource(MediaRecorder.AudioSource.MIC)
                            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                            r.setAudioChannels(1)
                            r.setAudioSamplingRate(16000)
                            r.setAudioEncodingBitRate(24000)
                            r.setMaxDuration(46000)
                            r.setOutputFile(note.absolutePath)
                            r.prepare();r.start()
                        }catch(e:Exception){finish(false);throw e}
                        result.success(null)
                    }
                    "finishRecord"->result.success(finish(Membership.ready && call.argument<Boolean>("send")==true))
                    "play"->{
                        check(recorder==null&&links.values.none{it.voice})
                        stopPlayer()
                        val data=call.argument<ByteArray>("data")!!
                        require(data.size in 1..196608)
                        sound.writeBytes(data)
                        val p=MediaPlayer()
                        player=p;p.setDataSource(sound.absolutePath)
                        p.setOnCompletionListener{if(it===player)stopPlayer()}
                        p.setOnErrorListener{mp,_,_-> if(mp===player)stopPlayer();true}
                        p.setOnPreparedListener{if(it===player)it.start()}
                        p.prepareAsync();result.success(null)
                    }
                    "stop"->{stopPlayer();result.success(null)}
                    "open"->{
                        val voice=call.argument<Boolean>("voice")==true
                        val camera=voice&&call.argument<Boolean>("video")==true
                        if(voice){
                            progress?.stop()
                            check(permitted()&&recorder==null&&(!camera||cameraPermitted()))
                            stopPlayer()
                        }
                        link?.end()
                        check(links.size<20)
                        val next=Link(id,voice,camera)
                        links[id]=next
                        try{next.start(call.argument<Boolean>("offer")==true,call.argument<String>("share"))}catch(e:Exception){next.end(); throw e}
                        result.success(true)
                    }
                    "restart"->{link?.restart();result.success(null)}
                    "signal"->{link?.signal(call);result.success(null)}
                    "drop"->{progress?.stop(id);link?.end();result.success(null)}
                    "mute"->{link?.track?.setEnabled(call.argument<Boolean>("on")!=true);result.success(null)}
                    "speaker"->{if(link?.voice==true)audio.isSpeakerphoneOn=call.argument<Boolean>("on")==true;result.success(null)}
                    "verifyTransfer"->{
                        val key=call.argument<String>("key")!!
                        require(key.matches(Regex("[0-9a-f]{64}")))
                        val token=checkNotNull(Membership.session)
                        val tmp=File(app.filesDir,"transfers/$key.part")
                        Thread{
                            val hash=runCatching {
                                val md=java.security.MessageDigest.getInstance("SHA-256")
                                tmp.inputStream().use { src->
                                    val bytes=ByteArray(256*1024)
                                    while(true){
                                        check(Membership.permits(token))
                                        val n=src.read(bytes)
                                        if(n<0)break
                                        md.update(bytes,0,n)
                                    }
                                }
                                md.digest().joinToString(""){"%02x".format(it)}
                            }.getOrNull()
                            handler.post { result.success(hash) }
                        }.start()
                    }
                    "send"->{
                        val frame=call.argument<ByteArray>("data")!!
                        val budget=call.argument<Int>("fileBudget")
                        if(link!=null && budget!=null)link.sendFile(frame,budget,call.argument<Boolean>("inCall")==true,result)
                        else result.success(link?.send(frame)==true)
                    }
                    else->result.notImplemented()
                }
            }catch(e:Exception){result.error("MEDIA",e.javaClass.simpleName,null)}
        }
    }
    private fun finish(send:Boolean):ByteArray?{
        val r=recorder?:return null
        recorder=null
        return try{
            r.stop()
            if(send&&note.length() in 1..196608)note.readBytes() else null
        }catch(_:Exception){null}finally{runCatching{r.release()};note.delete()}
    }
    private fun stopPlayer(){
        if(player==null)return
        player?.release();player=null;sound.delete()
        ch.invokeMethod("event",mapOf("event" to "played"))
    }
    fun stopMedia(leaveApp:Boolean=true){
        background=true
        progress?.stop();finish(false);stopPlayer()
        for(x in links.values.toList()) {
            if(!x.voice)continue
            if(leaveApp&&!x.camera&&VoiceService.owns(x.id))continue
            x.event("hangup")
            x.end()
        }
    }
    fun shutdown(){
        Membership.forget(this)
        stopMedia(false)
        for(x in links.values.toList())x.end()
        stopped=true
        runCatching { connectivity.unregisterNetworkCallback(monitor) }
        ch.setMethodCallHandler(null)
        videoFactory?.dispose();videoFactory=null
        factory?.dispose();factory=null
        egl?.release();egl=null
    }
    private fun rtc():PeerConnectionFactory{
        factory?.let{return it}
        PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(app).createInitializationOptions())
        return PeerConnectionFactory.builder()
            .setVideoEncoderFactory(DefaultVideoEncoderFactory(null,true,true))
            .setVideoDecoderFactory(DefaultVideoDecoderFactory(null))
            .createPeerConnectionFactory().also{factory=it}
    }
    private fun videoRtc(): PeerConnectionFactory {
        videoFactory?.let { return it }
        rtc()
        val context=(egl ?: EglBase.create().also{egl=it}).eglBaseContext
        return PeerConnectionFactory.builder()
            .setVideoEncoderFactory(DefaultVideoEncoderFactory(context,true,true))
            .setVideoDecoderFactory(DefaultVideoDecoderFactory(context))
            .createPeerConnectionFactory().also{videoFactory=it}
    }
    private inner class Link(val id:String,val voice:Boolean,val camera:Boolean):PeerConnection.Observer {
        private val member = checkNotNull(Membership.session)
        var video:VideoCall?=null
        private var pc:PeerConnection?=null
        // One accepted call may add tracks to an authenticated data peer.
        // A disconnected chat can detach while its media session recovers.
        private var parent:Link?=null
        @Volatile private var mediaOwner:Link?=null
        @Volatile private var detached=false
        private var localSet=false
        private var data:DataChannel?=null
        private var source:AudioSource?=null
        var track:AudioTrack?=null
        var established = false
        private var offerer = false
        private var epoch = 0
        private var applied = -1
        private val early = mutableMapOf<Int,MutableList<IceCandidate>>()
        private var remote=false
        private var changedAudio=false

        @Volatile private var closed=false
        fun event(e:String,vararg extras:Pair<String,Any?>){
            if(links[id]===this&&!closed&&!stopped)ch.invokeMethod("event",mapOf("id" to id,"event" to e,*extras))
        }
        private fun later(work:()->Unit){handler.post{
            if((links[id]===this || detached && mediaOwner!=null)&&!closed&&!stopped)try{
                if (Membership.permits(member)) work() else end()
            }catch(e:Exception){event("down")}
        }}
        private fun newPeer(f:PeerConnectionFactory):PeerConnection{
            val extra=runCatching { relay.servers() }.getOrDefault(emptyList())
            val cfg=PeerConnection.RTCConfiguration(extra+listOf(
                PeerConnection.IceServer.builder("stun:stun.cloudflare.com:3478").createIceServer(),
                PeerConnection.IceServer.builder("stun:stun.l.google.com:19302").createIceServer()))
            cfg.sdpSemantics=PeerConnection.SdpSemantics.UNIFIED_PLAN
            // Match the original data channel configuration. Voice/video
            // keep continuous ICE gathering to survive changes of route.
            if(voice){
                cfg.continualGatheringPolicy=PeerConnection.ContinualGatheringPolicy.GATHER_CONTINUALLY
                cfg.tcpCandidatePolicy=PeerConnection.TcpCandidatePolicy.ENABLED
                cfg.candidateNetworkPolicy=PeerConnection.CandidateNetworkPolicy.ALL
                cfg.disableIPv6OnWifi=false
                cfg.maxIPv6Networks=5
                cfg.iceBackupCandidatePairPingInterval=3000
                cfg.stunCandidateKeepaliveIntervalMs=10000
            }
            return f.createPeerConnection(cfg,this)?:error("PC")
        }
        fun start(offer:Boolean, share:String?){
            offerer=offer
            val base=if(share!=null){
                check(voice && share.length==20)
                checkNotNull(links[share]).also {
                    check(!it.voice && it.mediaOwner==null && it.member===member &&
                        it.data?.state()==DataChannel.State.OPEN &&
                        it.pc?.signalingState()==PeerConnection.SignalingState.STABLE)
                }
            }else null
            val f=if(camera && base==null) videoRtc() else rtc()
            if(camera && egl==null)egl=EglBase.create()
            val p=if(base==null)newPeer(f) else checkNotNull(base.pc)
            pc=p
            if(base!=null){
                parent=base
                base.mediaOwner=this
            }
            if(voice){
                check(!background)
                if(!camera) VoiceService.begin(activity,id){kind->
                    if(kind=="hangup" || background){
                        event("hangup")
                        end()
                    }else event(kind)
                }
                priorMode=audio.mode;priorSpeaker=audio.isSpeakerphoneOn;changedAudio=true
                audio.mode=AudioManager.MODE_IN_COMMUNICATION
                audio.isSpeakerphoneOn=camera
                source=f.createAudioSource(MediaConstraints())
                track=f.createAudioTrack("mic",source!!)
                p.addTrack(track!!,listOf("lotus"))
                if(camera) {
                    val v=VideoCall(activity,textures,egl!!.eglBaseContext){kind,fields->
                        event(kind,*fields.toList().toTypedArray())
                    }
                    video=v
                    v.start(f,p)
                    adaptRoute()
                }
            }else if(offer)watch(p.createDataChannel("lotus",DataChannel.Init()))
            if(offer)p.createOffer(Observer(),MediaConstraints())
        }
        fun adaptRoute(){
            if(closed || !camera)return
            runCatching{
                val cell=connectivity.getNetworkCapabilities(connectivity.activeNetwork)
                    ?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR)==true
                video?.route(cell)
                pc?.setBitrate(null,if(cell)230000 else 550000,null)
            }
        }
        // Only the original caller initiates a restart, avoiding offer glare.
        // Reuse the existing connection, tracks, textures and audio session.
        fun restart() {
            if(!voice || !offerer || closed)return
            val p=pc?:return
            epoch++
            established=false
            localSet=false
            remote=false
            early.keys.removeAll { it < epoch }
            p.restartIce()
            val constraints=MediaConstraints().apply {
                mandatory.add(MediaConstraints.KeyValuePair("IceRestart","true"))
            }
            p.createOffer(Observer(), constraints)
        }
        private inner class Observer(val revision:Int=epoch,val done:()->Unit={}):SdpObserver{
            override fun onCreateSuccess(d:SessionDescription)=later{
                if(revision==epoch)pc?.setLocalDescription(Observer{
                    localSet=true
                    event("signal","epoch" to revision,"kind" to d.type.canonicalForm(),"sdp" to d.description)
                    connectedIfReady()
                },d)
            }
            override fun onSetSuccess()=later{if(revision==epoch)done()}
            override fun onSetFailure(m:String)=later{failed()}
            override fun onCreateFailure(m:String)=later{failed()}
            private fun failed(){
                if(revision==epoch) {
                    applied=-1
                    event(if(voice && epoch>0)"unstable" else "down")
                }
            }
        }
        fun signal(c:MethodCall){
            val kind=c.argument<String>("kind")!!
            val sdp=c.argument<String>("sdp")!!
            val revision=if(voice)c.argument<Int>("epoch")?:0 else 0
            if(revision<epoch || revision<0 || sdp.length>90000)return
            if(kind=="ice"){
                val ice=IceCandidate(c.argument<String>("mid"),c.argument<Int>("line")?:0,sdp)
                if(remote && epoch==revision)pc?.addIceCandidate(ice)
                else if(early.containsKey(revision)||early.size<3) {
                    val candidates=early.getOrPut(revision){mutableListOf()}
                    if(candidates.size<128)candidates.add(ice)
                }
            }else{
                if(revision==applied)return
                if(offerer && (kind!="answer" || revision!=epoch))return
                if(!offerer && kind!="offer")return
                remote=false
                epoch=revision
                applied=revision
                if(kind=="offer"){localSet=false;established=false}
                early.keys.removeAll{it<epoch}
                val d=SessionDescription(SessionDescription.Type.fromCanonicalForm(kind),sdp)
                pc?.setRemoteDescription(Observer{
                    remote=true
                    // Retain the receiver owned by this connection rather than
                    // retaining transceiver callbacks across native threads.
                    if(camera && !attachedVideo){
                        val remoteVideo=pc?.receivers?.mapNotNull { it.track() as? VideoTrack }?.firstOrNull()
                        if(remoteVideo!=null) {
                            remoteVideo.setEnabled(true)
                            video?.attach(remoteVideo)
                            attachedVideo=true
                        }
                    }
                    early.remove(epoch)?.forEach{pc?.addIceCandidate(it)}
                    connectedIfReady()
                    if(kind=="offer")pc?.createAnswer(Observer(),MediaConstraints())
                },d)
            }
        }
        private var attachedVideo=false
        // A bundled transport already has ICE. Wait for both descriptions,
        // live audio (and video when requested), not just the data ICE state.
        private fun connectedIfReady(){
            if(!voice || closed || !localSet || !remote || !Membership.permits(member))return
            val p=pc?:return
            if(p.connectionState()!=PeerConnection.PeerConnectionState.CONNECTED)return
            if(p.signalingState()!=PeerConnection.SignalingState.STABLE)return
            if(established)return
            val tracks=p.transceivers.filter {
                it.currentDirection==RtpTransceiver.RtpTransceiverDirection.SEND_RECV
            }.mapNotNull { it.receiver.track() }
            if(tracks.none{it is AudioTrack} || camera && tracks.none{it is VideoTrack})return
            established=true
            event("up")
        }
        private fun unstable(){
            if(closed)return
            established=false
            event("unstable")
        }
        override fun onIceCandidate(c:IceCandidate)=later{
            val target=mediaOwner?:this
            target.event("signal","epoch" to target.epoch,"kind" to "ice","sdp" to c.sdp,"line" to c.sdpMLineIndex,"mid" to c.sdpMid)
        }
        override fun onConnectionChange(state:PeerConnection.PeerConnectionState)=later{
            val target=mediaOwner?:this
            when(state){
                PeerConnection.PeerConnectionState.CONNECTED -> target.connectedIfReady()
                PeerConnection.PeerConnectionState.DISCONNECTED,PeerConnection.PeerConnectionState.FAILED ->
                    if(target.voice)target.unstable()
                else -> Unit
            }
        }
        override fun onIceConnectionChange(v:PeerConnection.IceConnectionState)=later{
            val target=mediaOwner?:this
            when(v){
                PeerConnection.IceConnectionState.CLOSED->{target.event("down");if(target!==this)event("down")}
                PeerConnection.IceConnectionState.FAILED,PeerConnection.IceConnectionState.DISCONNECTED->{
                    if(target.voice)target.unstable()
                    if(!voice)event(if(v==PeerConnection.IceConnectionState.FAILED)"down" else "unstable")
                }
                PeerConnection.IceConnectionState.CONNECTED,PeerConnection.IceConnectionState.COMPLETED->target.connectedIfReady()
                else->Unit
            }
        }
        private val lane=FileLane(handler,
            { !closed && !detached && Membership.permits(member) },
            { frame->event("data","data" to frame) },
            { frame,limit->send(frame,limit) })
        fun sendFile(bytes:ByteArray,budget:Int,quiet:Boolean,result:MethodChannel.Result){
            val p=pc
            if(voice || closed || p==null){result.success(false);return}
            lane.submit(p,bytes,budget,quiet || mediaOwner!=null,result)
        }
        override fun onDataChannel(d:DataChannel)=later{
            when{
                !voice && !detached && d.label()==FileLane.LABEL -> lane.accept(d)
                !voice && !detached && data==null -> watch(d)
                else -> d.close()
            }
        }
        private fun watch(d:DataChannel){
            data=d
            val buf=ByteArrayOutputStream()
            val observer=object:DataChannel.Observer{
                override fun onBufferedAmountChange(previousAmount:Long){}
                override fun onStateChange()=later{
                    when(d.state()){
                        DataChannel.State.OPEN->event("up")
                        DataChannel.State.CLOSED->event("down")
                        else->Unit
                    }
                }
                override fun onMessage(b:DataChannel.Buffer){
                    if (!Membership.permits(member)) return
                    val n=b.data.remaining()
                    if(n !in 2..12500||buf.size()+n>430000){buf.reset();later{event("down")};return}
                    val last=b.data.get().toInt()==1
                    val bytes=ByteArray(n-1)
                    b.data.get(bytes);buf.write(bytes)
                    if(last){
                        val frame=buf.toByteArray();buf.reset()
                        later{event("data","data" to frame)}
                    }
                }
            }
            d.registerObserver(observer);observer.onStateChange()
        }
        fun send(bytes:ByteArray,threshold:Long=2097152L):Boolean{
            if (!Membership.permits(member)) return false
            val d=data?:return false
            if(bytes.size !in 1..427000||d.state()!=DataChannel.State.OPEN||d.bufferedAmount()>threshold)return false
            var offset=0
            while(offset<bytes.size){
                val amount=minOf(12000,bytes.size-offset)
                val b=ByteBuffer.allocate(amount+1)
                b.put(if(offset+amount==bytes.size)1.toByte() else 0.toByte())
                b.put(bytes,offset,amount);b.flip()
                if(!d.send(DataChannel.Buffer(b,true))){later{event("down")};return false}
                offset+=amount
            }
            return true
        }
        override fun onAddTrack(receiver:RtpReceiver, streams:Array<out MediaStream>){
            val media=receiver.track() ?: return
            val target=mediaOwner?:this
            media.setEnabled(Membership.permits(member) && target.voice && (media !is VideoTrack || target.camera))
        }
        override fun onRenegotiationNeeded(){}
        override fun onIceCandidatesRemoved(c:Array<out IceCandidate>){}
        override fun onIceGatheringChange(v:PeerConnection.IceGatheringState){}
        override fun onIceConnectionReceivingChange(v:Boolean){}
        override fun onSignalingChange(v:PeerConnection.SignalingState){}
        override fun onAddStream(s:MediaStream){}
        override fun onRemoveStream(s:MediaStream){}
        fun end(){
            if(closed)return
            lane.close()
            if(mediaOwner!=null){
                // Route changes rebuild data without destroying a call's ICE
                // restart context. The voice link now owns final disposal.
                detached=true
                if(links[id]===this)links.remove(id)
                data?.unregisterObserver();data?.dispose();data=null
                return
            }
            if(camera)(bound as? MainActivity)?.finishPip()
            closed=true
            if(links[id]===this)links.remove(id)
            if(voice&&!camera)VoiceService.end(app,id)
            video?.close();video=null
            data?.unregisterObserver();data?.dispose();data=null
            val owner=parent
            if(owner!=null){
                parent=null
                owner.mediaOwner=null
                // Discard the media-bearing connection, including all senders.
                // A fresh, data-only connection is established automatically.
                if(!owner.detached && Membership.permits(member))owner.event("reopen")
                owner.end()
            } else pc?.dispose()
            pc=null
            track?.dispose();source?.dispose()
            if(changedAudio){audio.isSpeakerphoneOn=priorSpeaker;audio.mode=priorMode}
        }
    }
}
