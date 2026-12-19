package cn.lotuslink.lianxin

import java.io.InputStream

// Read just the crashing tid, signal and known libraries on that thread.
// Other protobuf fields, including logs, registers and memory, are skipped.
// Never persist a trace or return arbitrary strings from one.
internal object CrashModules {
    private const val limit = 3 * 1024 * 1024
    private class Wire(val bytes:ByteArray,var pos:Int,val end:Int) {
        fun number():Int {
            var value=0
            for(i in 0..9){
                check(pos < end)
                val part=bytes[pos++].toInt() and 255
                if(i<5)value=value or ((part and 127) shl (i*7))
                if(part<128)return value
            }
            error("varint")
        }
        fun fields(visit:(Int,Int,Wire?)->Unit) {
            while(pos<end) {
                val key=number()
                val field=key ushr 3
                when(key and 7) {
                    0 -> visit(field,number(),null)
                    1 -> pos+=8
                    2 -> {
                        val size=number()
                        check(size in 0..(end-pos))
                        val nested=Wire(bytes,pos,pos+size)
                        pos+=size
                        visit(field,0,nested)
                    }
                    5 -> pos+=4
                    else -> error("tag")
                }
            }
        }
        fun module():String? {
            if(end-pos !in 1..1024)return null
            val name=String(bytes,pos,end-pos,Charsets.UTF_8).substringAfterLast('/').lowercase()
            return when {
                "libjingle_peerconnection" in name -> "WebRTC"
                "libflutter.so" in name -> "Flutter Engine"
                "libapp.so" in name -> "App Logic"
                "vulkan" in name || "adreno" in name || "mali" in name ||
                    "libgles" in name -> "Graphics"
                "libaudio" in name -> "Audio"
                "libmediandk" in name || "libstagefright" in name -> "Media"
                else -> null
            }
        }
    }
    fun read(input:InputStream):String {
        val bytes=ByteArray(limit)
        var used=0
        while(used<limit){
            val n=input.read(bytes,used,limit-used)
            if(n<=0)break
            used+=n
        }
        var tid=-1
        var signal=0
        val stacks=mutableMapOf<Int,Wire>()
        runCatching {
            Wire(bytes,0,used).fields { field,value,v ->
                when(field){
                    6 -> tid=value
                    10 -> v?.fields { tag,n,_ -> if(tag==1)signal=n }
                    16 -> {
                        var key=-1
                        var record:Wire?=null
                        v?.fields { tag,n,data -> if(tag==1)key=n else if(tag==2)record=data }
                        record?.let { if(key>0 && stacks.size<256)stacks[key]=it }
                    }
                }
            }
        }
        val modules=linkedSetOf<String>()
        runCatching {
            stacks[tid]?.fields { field,_,frame ->
                if(field==4)frame?.fields{ tag,_,file ->
                    if(tag==6)file?.module()?.let{modules.add(it)}
                }
            }
        }
        return listOfNotNull(
            if(signal in 1..64)"Signal $signal" else null,
            if(modules.isNotEmpty()) "Stack modules: "+modules.take(3).joinToString(", ") else null
        ).joinToString(", ")
    }
}
