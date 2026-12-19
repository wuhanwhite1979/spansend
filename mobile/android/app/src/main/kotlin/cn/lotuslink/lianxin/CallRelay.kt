package cn.lotuslink.lianxin

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import org.webrtc.PeerConnection
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Optional, user-supplied TURN account. Do not expose the credential in
 * snapshots, logs, account exports, signaling or the installer. */
internal class CallRelay(context:Context) {
    private val prefs=context.getSharedPreferences("call_network",Context.MODE_PRIVATE)
    private val alias="lotus.relay"
    private fun key():SecretKey{
        val store=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}
        (store.getKey(alias,null) as? SecretKey)?.let{return it}
        val gen=KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return gen.generateKey()
    }
    private fun settings():JSONObject?=runCatching{
        val raw=prefs.getString("v1",null)?:return null
        val bytes=Base64.decode(raw,Base64.NO_WRAP)
        val c=Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE,key(),GCMParameterSpec(128,bytes,0,12))
        JSONObject(String(c.doFinal(bytes,12,bytes.size-12),Charsets.UTF_8))
    }.getOrNull()
    fun info():Map<String,String>{
        val s=settings()?:return emptyMap()
        return mapOf("urls" to s.getString("urls"),"user" to s.getString("user"))
    }
    private fun urls(raw:String):List<String>{
        val lines=raw.lines().map{it.trim()}.filter{it.isNotEmpty()}.distinct()
        require(lines.size in 1..6)
        val syntax=Regex("""^turns?:(?:[a-zA-Z0-9.-]{1,253}|\[[a-fA-F0-9:]+])(?::([0-9]{1,5}))?(?:\?transport=(tcp|udp))?$""")
        for(url in lines){
            val m=syntax.matchEntire(url)?:error("address")
            val port=m.groups[1]?.value?.toInt()?:3478
            require(port in 1..65535 && !(url.startsWith("turns:")&&url.endsWith("=udp")))
        }
        return lines
    }
    fun save(raw:String,user:String,pass:String){
        if(raw.isBlank()){prefs.edit().clear().apply();return}
        val list=urls(raw)
        val pwd=pass.ifEmpty{
            val previous=settings()?:error("password")
            require(previous.getString("urls")==list.joinToString("\n")&&previous.getString("user")==user)
            previous.getString("password")
        }
        require(user.isNotBlank()&&user.length<=512&&pwd.isNotBlank()&&pwd.length<=1024)
        val value=JSONObject().put("urls",list.joinToString("\n")).put("user",user).put("password",pwd)
        val c=Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE,key())
        val data=c.iv+c.doFinal(value.toString().toByteArray())
        prefs.edit().putString("v1",Base64.encodeToString(data,Base64.NO_WRAP)).apply()
    }
    fun servers():List<PeerConnection.IceServer>{
        val s=settings()?:return emptyList()
        return urls(s.getString("urls")).map{
            PeerConnection.IceServer.builder(it).setUsername(s.getString("user")).setPassword(s.getString("password")).createIceServer()
        }
    }
}
