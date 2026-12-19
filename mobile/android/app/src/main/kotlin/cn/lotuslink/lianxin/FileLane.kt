package cn.lotuslink.lianxin

import android.os.Handler
import android.os.SystemClock
import java.util.concurrent.atomic.AtomicBoolean
import io.flutter.plugin.common.MethodChannel
import org.webrtc.DataChannel
import org.webrtc.PeerConnection
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.ArrayDeque

/** One ordered file stream per direction on the authenticated WebRTC
 * transport. No new port, public relay, separate account or unencrypted socket.
 * Only v3 downloaders advertise this capability. */
internal class FileLane(
    private val main:Handler, private val permits:()->Boolean,
    private val deliver:(ByteArray)->Unit,
    private val fallback:(ByteArray,Long)->Boolean
) {
    companion object { const val LABEL="lotus-files-3" }
    private class Job(val bytes:ByteArray,val limit:Long,val result:MethodChannel.Result){
        val deadline = SystemClock.elapsedRealtime() + 4000L
    }
    private val queue=ArrayDeque<Job>()
    private var out:DataChannel?=null
    private var incoming:DataChannel?=null
    private var tried=false
    private var acknowledged=false
    @Volatile private var closed=false
    private val waiting=AtomicBoolean(false)
    @Volatile private var lastMark=0L
    private val retry=Runnable { pump() }

    private fun open(pc:PeerConnection) {
        tried=true
        try{
            val stream=pc.createDataChannel(LABEL,DataChannel.Init()) ?:return
            out=stream
            stream.registerObserver(object:DataChannel.Observer{
                override fun onBufferedAmountChange(previous:Long){
                    if(!closed && previous>=lastMark && waiting.compareAndSet(true,false)) main.post(retry)
                }
                override fun onStateChange(){ main.post {
                    if(!closed && out===stream && stream.state()==DataChannel.State.CLOSED){
                        acknowledged=false
                        pump()
                    }
                }}
                override fun onMessage(b:DataChannel.Buffer){
                    if(b.data.remaining()==1 && b.data.get().toInt()==3)main.post{
                        if(!closed && out===stream){ acknowledged=true;pump() }
                    }
                }
            })
        }catch(_:Exception){acknowledged=false}
    }

    fun accept(d:DataChannel){
        if(closed || incoming!=null || !permits()){d.close();return}
        incoming=d
        val buf=ByteArrayOutputStream()
        var signalled=false
        val listener=object:DataChannel.Observer{
            override fun onBufferedAmountChange(previous:Long){}
            override fun onStateChange(){ main.post {
                if(!closed && !signalled && permits() && d.state()==DataChannel.State.OPEN){
                    signalled=runCatching{d.send(DataChannel.Buffer(ByteBuffer.wrap(byteArrayOf(3)),true))}.getOrDefault(false)
                }
            }}
            override fun onMessage(b:DataChannel.Buffer){
                if(closed || !permits())return
                val n=b.data.remaining()
                if(!b.binary || n !in 2..61441 || buf.size()+n-1>294941){buf.reset();return}
                val last=b.data.get().toInt()==1
                val bytes=ByteArray(n-1)
                b.data.get(bytes)
                buf.write(bytes)
                if(last){
                    val block=buf.toByteArray()
                    buf.reset()
                    if(block.size>29 && block[0]==0xf1.toByte())main.post{
                        if(!closed && permits())deliver(block)
                    }
                }
            }
        }
        d.registerObserver(listener)
        listener.onStateChange()
    }

    fun submit(pc:PeerConnection,bytes:ByteArray,limit:Int,quiet:Boolean,result:MethodChannel.Result){
        if(closed || !permits() || bytes.size !in 30..294941 ||
            bytes[0]!=0xf1.toByte() || queue.size>=5){result.success(false);return}
        if(!tried && !quiet && bytes.size>98333)open(pc)
        queue.add(Job(bytes,if(quiet)98304L else limit.coerceIn(196608,3145728).toLong(),result))
        pump()
    }
    private fun pump(){
        main.removeCallbacks(retry)
        waiting.set(false)
        if(closed || queue.isEmpty())return
        val job=queue.first()
        val d=out
        try {
            if(!permits()){close();return}
            // A stalled route must not pin a method reply indefinitely.
            // A false result lets Dart re-check the upload and recipient.
            if(SystemClock.elapsedRealtime() >= job.deadline) {
                queue.removeFirst()
                job.result.success(false)
                if(queue.isNotEmpty())main.post(retry)
                return
            }
            val fast=acknowledged && d!=null && d.state()==DataChannel.State.OPEN
            if(fast && d!!.bufferedAmount()>job.limit){
                lastMark=job.limit
                waiting.set(true)
                main.postDelayed(retry,16)
                return
            }
            val ok=if(fast)write(d!!,job.bytes,job.limit<=98304L)
                else fallback(job.bytes,minOf(job.limit,393216L))
            queue.removeFirst()
            job.result.success(ok)
        }catch(_:Exception){
            if(queue.peekFirst()===job){queue.removeFirst();job.result.success(false)}
            acknowledged=false
        }
        if(queue.isNotEmpty())main.post(retry)
    }
    private fun write(d:DataChannel,bytes:ByteArray,quiet:Boolean):Boolean{
        var offset=0
        val mtu=if(quiet)12000 else 48*1024
        while(offset<bytes.size){
            val n=minOf(mtu,bytes.size-offset)
            val b=ByteBuffer.allocate(n+1)
            b.put(if(offset+n==bytes.size)1.toByte() else 0.toByte())
            b.put(bytes,offset,n);b.flip()
            if(!d.send(DataChannel.Buffer(b,true))){
                acknowledged=false
                runCatching{d.close()}
                return false
            }
            offset+=n
        }
        return true
    }
    fun close(){
        if(closed)return
        closed=true;waiting.set(false)
        main.removeCallbacks(retry)
        while(queue.isNotEmpty())queue.removeFirst().result.success(false)
        for(channel in listOfNotNull(out,incoming)){
            runCatching { channel.unregisterObserver() }
            runCatching { channel.dispose() }
        }
        out=null;incoming=null
    }
}
